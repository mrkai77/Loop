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

    var isPending: Bool {
        state.withLock { $0 == .pending }
    }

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

        var keys: Set<CGKeyCode> { Set(keysByCode.values) }

        mutating func press(_ code: CGKeyCode, as key: CGKeyCode, isRepeat: Bool) {
            guard keysByCode[code] == nil, !isRepeat || matchingCode(for: code) == nil else { return }
            keysByCode[code] = key
        }

        mutating func release(_ code: CGKeyCode) {
            // Fn can change the reported code before the matching key-up
            if let code = matchingCode(for: code) { keysByCode[code] = nil }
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
    }

    // Parameters
    private let openCallback: (Selection, KeybindOpenRequest?) -> ()
    private let closeCallback: (Bool) -> ()
    private let checkIfLoopOpen: () -> Bool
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
    private lazy var triggerDelayTimer = TriggerDelayTimer<Selection> { [openCallback] selection in
        openCallback(selection, nil)
    }

    private let doubleClickTimer = DoubleClickTimer()

    /// Initializes a ``KeybindTrigger``.
    /// - Parameters:
    ///   - openCallback: what to do when the trigger key is pressed, and Loop should be activated.
    ///   - closeCallback: what to do when the trigger key is released, and Loop should be closed.
    init(
        openCallback: @escaping (Selection, KeybindOpenRequest?) -> (),
        closeCallback: @escaping (Bool) -> (),
        checkIfLoopOpen: @escaping () -> Bool,
        checkIfOpeningFromKeybind: @escaping () -> Bool
    ) {
        self.openCallback = openCallback
        self.closeCallback = closeCallback
        self.checkIfLoopOpen = checkIfLoopOpen
        self.checkIfOpeningFromKeybind = checkIfOpeningFromKeybind
    }

    func start() async {
        guard await AccessibilityManager.shared.isGranted else {
            return
        }

        stop()

        let eventMonitor = ActiveEventMonitor(
            "keybind_trigger",
            events: [.keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event -> ActiveEventMonitor.EventHandling in
            guard let self else { return .forward }

            return handle(event)
        }

        eventMonitor.start()
        self.eventMonitor = eventMonitor
    }

    private func handle(_ event: CGEvent) -> ActiveEventMonitor.EventHandling {
        let rawKeyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        fnKeyState.update(type: event.type, keyCode: rawKeyCode, flags: event.flags)

        let keyCode = rawKeyCode.baseKey(isFnPressed: fnKeyState.isPressed)
        let filteredFlags = fnKeyState.filteredFlags(event.flags)
        let isModifierUp = event.type == .flagsChanged
            && filteredFlags.keyCodes.isStrictSubset(of: effectiveEventFlags.keyCodes)

        let isLoopOpen = checkIfLoopOpen()
        let isARepeat = event.getIntegerValueField(.keyboardEventAutorepeat) == 1
        effectiveEventFlags = filteredFlags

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

        if result == .consume {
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

        // The key release that would close Loop no longer reaches the monitor, and a delayed open shouldn't fire after it
        triggerDelayTimer.cancel()
        doubleClickTimer.reset()
        if checkIfLoopOpen() || checkIfOpeningFromKeybind() {
            closeCallback(true)
        }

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
                return checkIfLoopOpen() ? .consume : .opening
            }
        case let .open(action, overrideExistingTriggerDelayAction):
            let actionKeys = trigger.pressedKeys(pressedKeys, modifiers: flags.keyCodes)
                .subtracting(trigger.normalizedKeys).baseModifiers
            let selection = Selection(
                action: action,
                reverseCycleWithShift: !decision.isBypassedKeybind && snapshot.backwardCycleKeys.contains(actionKeys)
            )
            let shouldConsume = openLoop(
                selection,
                bypassedKeybindID: decision.isBypassedKeybind ? action.id : nil,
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
        bypassedKeybindID: UUID?,
        isRepeat: Bool,
        overrideExistingTriggerDelayTimerAction: Bool,
        waitForAcceptance: Bool
    ) -> Bool {
        if checkIfLoopOpen() {
            openCallback(selection, nil) // Only update Loop to the latest action
            return true
        }

        if doubleClickToTrigger, !triggerDelayTimer.isActive,
           !doubleClickTimer.handleKeyDown(keybindID: bypassedKeybindID, isRepeat: isRepeat) {
            return false
        }

        if useTriggerDelay {
            startTriggerDelayTimer(
                startingAction: selection,
                overrideExistingTriggerDelayTimerAction: overrideExistingTriggerDelayTimerAction
            )
            return false
        }

        let request = waitForAcceptance ? KeybindOpenRequest() : nil
        openCallback(selection, request)
        return request?.waitForAcceptance() ?? false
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
                triggerDelayTimer.updateStartingAction(with: startingAction)
            }
        } else {
            // No active timer, create one with the provided startingAction.
            triggerDelayTimer.handleTrigger(startingAction: startingAction)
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
