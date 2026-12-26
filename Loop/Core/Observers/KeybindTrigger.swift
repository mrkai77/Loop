//
//  KeybindTrigger.swift
//  Loop
//
//  Created by Kai Azim on 2023-06-18.
//

import Cocoa
import Defaults
import os
import Scribe

/// Lets the event tap wait for Loop to accept a keybind before consuming its key
final class KeybindOpenRequest: Sendable {
    private enum State {
        case pending, accepted, rejected
    }

    private let state = OSAllocatedUnfairLock(initialState: State.pending)
    private let resolved = DispatchSemaphore(value: 0)

    func accept(beforeSignaling: () -> () = {}) -> Bool {
        resolve(.accepted, beforeSignaling: beforeSignaling)
    }

    func reject() {
        _ = resolve(.rejected)
    }

    func waitForAcceptance(until deadline: DispatchTime = .now() + .milliseconds(50)) -> Bool {
        _ = resolved.wait(timeout: deadline)
        reject()
        return state.withLock { $0 == .accepted }
    }

    private func resolve(_ newState: State, beforeSignaling: () -> () = {}) -> Bool {
        state.withLock { state in
            guard state == .pending else { return false }
            beforeSignaling()
            state = newState
            resolved.signal()
            return true
        }
    }
}

/// Monitors `keyDown`, `keyUp`, and `flagsChanged` events using an ActiveEventMonitor, invoking Loop’s open and close callbacks as needed.
/// Additionally, this class manages keybind action retrieval and updates Loop based on those actions.
@Loggable
final class KeybindTrigger {
    struct PressedKeys {
        private var keysByCode: [CGKeyCode: CGKeyCode] = [:]
        private var consumedCodes: Set<CGKeyCode> = []

        var keys: Set<CGKeyCode> { Set(keysByCode.values) }

        mutating func press(_ code: CGKeyCode, as key: CGKeyCode, isRepeat: Bool) {
            // Its modifier flags still reach the resolver, so pressing it alone matches the trigger key
            guard code != .kVK_Placeholder,
                  keysByCode[code] == nil,
                  !isRepeat || matchingCode(for: code) == nil
            else { return }
            keysByCode[code] = key
        }

        mutating func release(_ code: CGKeyCode) {
            // Fn can change the reported code before the matching key-up
            guard let code = matchingCode(for: code) else { return }
            keysByCode[code] = nil
            consumedCodes.remove(code)
        }

        /// Drops keys that are no longer held, in case their key-up never reached the tap (e.g. secure input took over)
        mutating func dropReleasedKeys(isKeyDown: (CGKeyCode) -> Bool) {
            for code in keysByCode.keys where !isKeyDown(code) && !isKeyDown(code.baseKey(isFnPressed: true)) {
                keysByCode[code] = nil
                consumedCodes.remove(code)
            }
        }

        mutating func markConsumed(_ code: CGKeyCode) {
            if let code = matchingCode(for: code) {
                consumedCodes.insert(code)
            }
        }

        func wasConsumed(_ code: CGKeyCode) -> Bool {
            matchingCode(for: code).map(consumedCodes.contains) ?? false
        }

        private func matchingCode(for code: CGKeyCode) -> CGKeyCode? {
            if keysByCode[code] != nil { return code }
            let key = code.baseKey(isFnPressed: true)
            return keysByCode.keys.first { $0.baseKey(isFnPressed: true) == key }
        }
    }

    struct Selection {
        let action: WindowAction
        let reverseCycleWithShift: Bool
        var bypassedKeys: Set<CGKeyCode>?

        func hasReleasedBypassKeys(pressedKeys: Set<CGKeyCode>) -> Bool {
            bypassedKeys.map { !$0.isSubset(of: pressedKeys) } ?? false
        }
    }

    struct DelayedSelection {
        let selection: Selection
        var normalFallback: Selection?

        func replacing(with selection: Selection) -> DelayedSelection {
            guard selection.bypassedKeys != nil else { return DelayedSelection(selection: selection) }
            let fallback = self.selection.bypassedKeys == nil ? self.selection : normalFallback
            return DelayedSelection(selection: selection, normalFallback: fallback)
        }

        func afterRelease(pressedKeys: Set<CGKeyCode>, triggerIsHeld: Bool) -> DelayedSelection? {
            guard selection.hasReleasedBypassKeys(pressedKeys: pressedKeys) else { return self }
            guard triggerIsHeld, let normalFallback else { return nil }
            return DelayedSelection(selection: normalFallback)
        }
    }

    // Parameters
    private let openCallback: (Selection, KeybindOpenRequest?) -> ()
    private let closeCallback: (Bool) -> ()
    private let inputInterruptedCallback: () -> ()
    private let checkIfLoopOpen: () -> Bool
    private let checkIfLoopHasNoWindow: () -> Bool
    private let checkIfOpeningFromKeybind: () -> Bool

    // State-tracking
    private var pressedKeys = PressedKeys()
    private var fnKeyState = FnKeyState()
    private(set) var effectiveEventFlags: CGEventFlags = []
    private var eventMonitor: ActiveEventMonitor?

    private var systemKeybindCache: Set<Set<CGKeyCode>> = []
    private var keybindCacheUpdatedAt: ContinuousClock.Instant?
    private let keybindCacheLifetime: ContinuousClock.Duration = .seconds(30)

    /// Special events only contain the globe key, as it can also be used as an emoji key.
    private let specialEventKeys: [CGKeyCode] = [.kVK_Globe_Emoji]

    /// Will be set to `false` if the mouse has been moved by LoopManager.
    var canPassthroughNextSpecialEvent = true

    private var useTriggerDelay: Bool { Defaults[.triggerDelay] > 0.1 }
    private var doubleClickToTrigger: Bool { Defaults[.doubleClickToTrigger] }
    private lazy var triggerDelayTimer = TriggerDelayTimer<DelayedSelection> { [openCallback] pending in
        openCallback(pending.selection, nil)
    }

    private let doubleClickTimer = DoubleClickTimer()

    /// Initializes a ``KeybindTrigger``.
    /// - Parameters:
    ///   - openCallback: what to do when the trigger key is pressed, and Loop should be activated.
    ///   - closeCallback: what to do when the trigger key is released, and Loop should be closed.
    ///   - inputInterruptedCallback: what to do when the keyboard tap stops reporting events.
    init(
        openCallback: @escaping (Selection, KeybindOpenRequest?) -> (),
        closeCallback: @escaping (Bool) -> (),
        inputInterruptedCallback: @escaping () -> (),
        checkIfLoopOpen: @escaping () -> Bool,
        checkIfLoopHasNoWindow: @escaping () -> Bool,
        checkIfOpeningFromKeybind: @escaping () -> Bool
    ) {
        self.openCallback = openCallback
        self.closeCallback = closeCallback
        self.inputInterruptedCallback = inputInterruptedCallback
        self.checkIfLoopOpen = checkIfLoopOpen
        self.checkIfLoopHasNoWindow = checkIfLoopHasNoWindow
        self.checkIfOpeningFromKeybind = checkIfOpeningFromKeybind
    }

    func start() async {
        guard await AccessibilityManager.shared.isGranted else {
            return
        }

        stop()

        let eventMonitor = ActiveEventMonitor(
            "keybind_trigger",
            events: [.keyDown, .keyUp, .flagsChanged],
            onTapDisabled: { [weak self] in self?.resetInputState() }
        ) { [weak self] event -> ActiveEventMonitor.EventHandling in
            guard let self else { return .forward }

            return handle(event)
        }

        eventMonitor.start()
        self.eventMonitor = eventMonitor
    }

    func handle(_ event: CGEvent) -> ActiveEventMonitor.EventHandling {
        // Loop's own desktop shortcuts go straight to the Dock without touching keybind state
        guard !event.isPostedByLoop else { return .forward }

        let rawKeyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        fnKeyState.update(type: event.type, keyCode: rawKeyCode, flags: event.flags)

        let keyCode = rawKeyCode.baseKey(isFnPressed: fnKeyState.isPressed)
        let filteredFlags = fnKeyState.filteredFlags(event.flags)
        let isModifierUp = event.type == .flagsChanged
            && filteredFlags.keyCodes.isStrictSubset(of: effectiveEventFlags.keyCodes)

        let isLoopOpen = checkIfLoopOpen()
        // The placeholder key is marked as a repeat, but each one is a new press (and can be double-clicked)
        let isARepeat = rawKeyCode != .kVK_Placeholder && event.getIntegerValueField(.keyboardEventAutorepeat) == 1
        effectiveEventFlags = filteredFlags

        // A stale key would stop the trigger key alone from ever matching again
        if event.type != .keyUp {
            pressedKeys.dropReleasedKeys { $0.isHeld() }
        }

        if event.type == .keyUp {
            pressedKeys.release(rawKeyCode)
        } else if event.type == .keyDown {
            pressedKeys.press(rawKeyCode, as: keyCode, isRepeat: isARepeat)
        }

        // Special events such as the emoji key
        if specialEventKeys.contains(keyCode) {
            let canPassthrough = canPassthroughNextSpecialEvent
            canPassthroughNextSpecialEvent = true // reset
            return canPassthrough ? .forward : .ignore
        }

        let eventType: KeybindResolver.EventType? = switch event.type {
        case .keyDown: .keyDown
        case .keyUp: .keyUp
        case .flagsChanged: isModifierUp ? .modifierUp : .flagsChanged
        default: nil
        }
        guard let eventType else { return .forward }

        let keys = pressedKeys.keys
        let result = performKeybind(
            type: eventType,
            isARepeat: isARepeat,
            pressedKeys: keys,
            flags: filteredFlags,
            isLoopOpen: isLoopOpen
        )

        if result == .consume || (event.type == .keyDown && isARepeat && pressedKeys.wasConsumed(rawKeyCode)) {
            if event.type == .keyDown { pressedKeys.markConsumed(rawKeyCode) }
            log.debug("Blocked event")
            return .ignore
        }

        // If this shouldn't consume the event, and Loop isn't in the process of opening (possibly due to trigger delays),
        // check if it was a system keybind (ex. screenshot), and in that case, passthrough and force-close Loop
        refreshSystemKeybindCacheIfNeeded()
        if result != .opening, event.type == .keyDown, systemKeybindCache.contains(keys) {
            closeLoop(forceClose: true)
        }

        return .forward
    }

    func stop() {
        eventMonitor?.stop()
        eventMonitor = nil
        resetInputState()
    }

    private func resetInputState() {
        // The key release that would close Loop no longer reaches the monitor, and a delayed open shouldn't fire after it
        triggerDelayTimer.cancel()
        doubleClickTimer.reset()
        inputInterruptedCallback()

        // Reset states
        pressedKeys = PressedKeys()
        effectiveEventFlags = []
        fnKeyState.reset()
        canPassthroughNextSpecialEvent = true
    }

    /// Determines if an event corresponds to a valid Loop action.
    /// - Parameters:
    ///   - type: the type of this event.
    ///   - isARepeat: whether this event is a repeat event.
    ///   - pressedKeys: the nonmodifier keys still held.
    ///   - flags: modifier flags associated with this event.
    ///   - isLoopOpen: whether Loop is currently open.
    /// - Returns: how the event tap should handle this event.
    private func performKeybind(
        type: KeybindResolver.EventType,
        isARepeat: Bool,
        pressedKeys: Set<CGKeyCode>,
        flags: CGEventFlags,
        isLoopOpen: Bool
    ) -> KeybindResolver.Handling {
        let snapshot = WindowActionCache.shared.snapshot
        let trigger = KeybindResolver.TriggerConfiguration(keys: snapshot.triggerKey, isSideDependent: snapshot.isTriggerSideDependent)
        let allPressedKeys = trigger.pressedKeys(pressedKeys, modifiers: flags.keyCodes)
        if type == .keyUp || type == .modifierUp {
            let triggerKeys = trigger.normalizedKeys
            let triggerIsHeld = !triggerKeys.isEmpty && triggerKeys.isSubset(of: allPressedKeys)
            triggerDelayTimer.updateStartingAction { pending in
                pending.afterRelease(pressedKeys: allPressedKeys.baseModifiers, triggerIsHeld: triggerIsHeld)
            }
        }
        let decision = KeybindResolver.resolve(
            .init(
                eventType: type,
                isRepeat: isARepeat,
                pressedKeys: pressedKeys,
                modifierKeys: flags.keyCodes,
                trigger: trigger,
                isLoopOpen: isLoopOpen,
                isOpeningFromKeybind: checkIfOpeningFromKeybind(),
                actionsByKeybind: snapshot.actionsByKeybind,
                bypassedActionsByKeybind: snapshot.bypassedActionsByKeybind
            )
        )
        if decision.notifyDoubleClickKeyUp {
            doubleClickTimer.handleKeyUp()
        }
        let shouldConsumeKey = decision.handling == .consumeIfLoopOpens
        switch decision.effect {
        case .none:
            if shouldConsumeKey {
                return checkIfLoopOpen() && !checkIfLoopHasNoWindow() ? .consume : .opening
            }
        case let .open(action, overrideExistingTriggerDelayAction):
            let actionKeys = allPressedKeys.subtracting(trigger.normalizedKeys).baseModifiers
            let selection = Selection(
                action: action,
                reverseCycleWithShift: !decision.isBypassedKeybind && snapshot.backwardCycleKeys.contains(actionKeys),
                bypassedKeys: decision.isBypassedKeybind ? allPressedKeys.baseModifiers : nil
            )
            let shouldConsume = openLoop(
                selection,
                isRepeat: isARepeat,
                overrideExistingTriggerDelayTimerAction: overrideExistingTriggerDelayAction,
                waitForAcceptance: shouldConsumeKey
            )
            if shouldConsumeKey {
                return shouldConsume ? .consume : .opening
            }
        case let .close(force):
            closeLoop(forceClose: force)
        }

        return decision.handling
    }

    /// Opens Loop and returns whether to consume the key
    private func openLoop(
        _ selection: Selection,
        isRepeat: Bool,
        overrideExistingTriggerDelayTimerAction: Bool,
        waitForAcceptance: Bool
    ) -> Bool {
        let isLoopOpen = checkIfLoopOpen()
        if !isLoopOpen {
            if doubleClickToTrigger, !triggerDelayTimer.isActive,
               !doubleClickTimer.handleKeyDown(keybindID: selection.bypassedKeys == nil ? nil : selection.action.id, isRepeat: isRepeat) {
                return false
            }

            if useTriggerDelay {
                startTriggerDelayTimer(
                    startingAction: selection,
                    overrideExistingTriggerDelayTimerAction: overrideExistingTriggerDelayTimerAction
                )
                return false
            }
        }

        let request = waitForAcceptance && (!isLoopOpen || checkIfLoopHasNoWindow()) ? KeybindOpenRequest() : nil
        openCallback(selection, request)
        return request?.waitForAcceptance() ?? isLoopOpen
    }

    private func closeLoop(forceClose: Bool) {
        triggerDelayTimer.cancel()
        if forceClose {
            doubleClickTimer.reset()
        }
        closeCallback(forceClose)
    }

    private func startTriggerDelayTimer(
        startingAction: Selection,
        overrideExistingTriggerDelayTimerAction: Bool
    ) {
        // If a trigger delay timer is already active, only update its startingAction when
        // overrideExistingTriggerDelayTimerAction is true. If it's false, keep the existing
        // timer and its startingAction.
        if triggerDelayTimer.isActive {
            if overrideExistingTriggerDelayTimerAction {
                triggerDelayTimer.updateStartingAction { $0.replacing(with: startingAction) }
            }
        } else {
            // No active timer, create one with the provided startingAction.
            triggerDelayTimer.handleTrigger(startingAction: DelayedSelection(selection: startingAction))
        }
    }

    private func refreshSystemKeybindCacheIfNeeded() {
        let shouldRefresh: Bool = if let keybindCacheUpdatedAt {
            keybindCacheUpdatedAt.duration(to: .now) > keybindCacheLifetime
        } else {
            true
        }

        guard shouldRefresh else {
            return
        }

        systemKeybindCache = CGKeyCode.systemKeybinds
        keybindCacheUpdatedAt = .now
    }
}
