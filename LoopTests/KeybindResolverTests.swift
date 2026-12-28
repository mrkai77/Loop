//
//  KeybindResolverTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-08-29.
//

import CoreGraphics
import Foundation
@testable import Loop
import Testing

struct KeybindResolverTests {
    private let triggerKey: Set<CGKeyCode> = [.kVK_Control]
    private let keyA: CGKeyCode = .kVK_LeftArrow
    private let keyB: CGKeyCode = .kVK_RightArrow

    @Test func consumesTheKeyOnlyWhenLoopAcceptsTheRequest() {
        let accepted = KeybindOpenRequest()
        #expect(accepted.accept())
        #expect(accepted.waitForAcceptance(until: .now()))

        let rejected = KeybindOpenRequest()
        rejected.reject()
        #expect(!rejected.waitForAcceptance(until: .now()))

        let expired = KeybindOpenRequest()
        #expect(!expired.waitForAcceptance(until: .now()))
        #expect(!expired.accept {
            Issue.record("An expired request must not publish an opening")
        })
    }

    @Test func doublePressMatchesTheSameBypassEvenWhenItsTriggerGoesDownFirst() {
        let timer = DoubleClickTimer()
        let keybindID = UUID()
        let now = Date.now

        #expect(!timer.handleKeyDown(now: now))
        timer.handleKeyUp(now: now)
        #expect(!timer.handleKeyDown(keybindID: keybindID, now: now))
        timer.handleKeyUp(now: now)

        #expect(!timer.handleKeyDown(now: now))
        #expect(timer.handleKeyDown(keybindID: keybindID, now: now))
    }

    @Test func keyRepeatCannotTurnALongPressIntoADoublePress() {
        let timer = DoubleClickTimer()
        let keybindID = UUID()
        let firstPress = Date.now
        let repeatTime = firstPress.addingTimeInterval(1)

        #expect(!timer.handleKeyDown(keybindID: keybindID, now: firstPress))
        #expect(!timer.handleKeyDown(keybindID: keybindID, isRepeat: true, now: repeatTime))
        timer.handleKeyUp(now: repeatTime)
        #expect(!timer.handleKeyDown(keybindID: keybindID, now: repeatTime))
    }

    @Test @MainActor func aCycleCanOpenWithoutAWindowWhenItsFirstStepCanRun() {
        let resize = WindowAction(.leftHalf)
        let focus = WindowAction(.focusRight)
        #expect(!LoopManager.canSelectWithoutWindow(WindowAction([resize])))
        #expect(!LoopManager.canSelectWithoutWindow(WindowAction([resize, focus])))
        #expect(LoopManager.canSelectWithoutWindow(WindowAction([focus, resize])))
    }

    @Test @MainActor func releasingABareBypassKeyCancelsItsDelay() {
        let timer = TriggerDelayTimer<KeybindTrigger.DelayedSelection> { _ in
            Issue.record("A cancelled trigger delay must not open Loop")
        }
        let selection = KeybindTrigger.Selection(
            action: WindowAction(.center),
            reverseCycleWithShift: false,
            bypassedKeys: [.kVK_Return]
        )
        timer.handleTrigger(startingAction: .init(selection: selection), delay: .seconds(10))
        timer.updateStartingAction { $0.afterRelease(pressedKeys: [.kVK_Return], triggerIsHeld: false) }
        #expect(timer.isActive)
        timer.updateStartingAction { $0.afterRelease(pressedKeys: [], triggerIsHeld: false) }
        #expect(!timer.isActive)
    }

    @Test @MainActor func releasingABypassChordRestoresTheHeldNormalTrigger() async throws {
        let cycle = WindowAction([.init(.leftHalf), .init(.rightHalf)])
        let normal = KeybindTrigger.Selection(action: cycle, reverseCycleWithShift: true)
        let bypass = KeybindTrigger.Selection(
            action: WindowAction(.maximize),
            reverseCycleWithShift: false,
            bypassedKeys: [.kVK_Control, .kVK_Return]
        )
        let (selections, continuation) = AsyncStream<KeybindTrigger.DelayedSelection>.makeStream()
        let timeout = Task {
            try? await Task.sleep(for: .seconds(1))
            continuation.finish()
        }
        defer { timeout.cancel() }
        let timer = TriggerDelayTimer<KeybindTrigger.DelayedSelection> { selection in
            continuation.yield(selection)
            continuation.finish()
        }
        timer.handleTrigger(startingAction: .init(selection: normal), delay: .milliseconds(20))
        timer.updateStartingAction { $0.replacing(with: bypass) }
        timer.updateStartingAction { $0.afterRelease(pressedKeys: [.kVK_Control], triggerIsHeld: true) }
        var iterator = selections.makeAsyncIterator()
        let accepted = try #require(await iterator.next())

        #expect(accepted.selection.action.id == normal.action.id)
        #expect(accepted.selection.reverseCycleWithShift)
        #expect(!timer.isActive)
        let replaced = KeybindTrigger.DelayedSelection(selection: normal).replacing(with: bypass)
        #expect(replaced.afterRelease(pressedKeys: [], triggerIsHeld: false) == nil)
    }

    @Test func overlappingChordDoesNotMatchItsSubsetOnKeyUp() throws {
        let singleCycle = WindowAction([
            .init(.leftHalf),
            .init(.rightHalf)
        ])
        let chordCycle = WindowAction([
            .init(.topHalf),
            .init(.bottomHalf)
        ])
        let actions: [Set<CGKeyCode>: WindowAction] = [
            [keyA]: singleCycle,
            [keyA, keyB]: chordCycle
        ]

        let singleDown = resolve(
            eventType: .keyDown,
            pressedKeys: [keyA],
            actions: actions
        )
        let chordDown = resolve(
            eventType: .keyDown,
            pressedKeys: [keyA, keyB],
            actions: actions
        )
        let chordKeyUp = resolve(
            eventType: .keyUp,
            pressedKeys: [keyA],
            actions: actions
        )

        try expectOpen(singleDown.effect, action: singleCycle, overridesDelayAction: true)
        try expectOpen(chordDown.effect, action: chordCycle, overridesDelayAction: true)
        #expect(chordKeyUp.effect == .none)
        #expect(chordKeyUp.handling == .forward)
    }

    @Test func cycleAutorepeatIsSuppressed() {
        let cycle = WindowAction([
            .init(.leftHalf),
            .init(.rightHalf)
        ])
        let decision = resolve(
            eventType: .keyDown,
            isRepeat: true,
            pressedKeys: [keyA],
            actions: [[keyA]: cycle]
        )

        #expect(decision.effect == .none)
        #expect(decision.handling == .consumeIfLoopOpens)
    }

    @Test func nonRepeatableActionAutorepeatIsSuppressed() {
        let action = WindowAction(.leftHalf)
        let decision = resolve(
            eventType: .keyDown,
            isRepeat: true,
            pressedKeys: [keyA],
            actions: [[keyA]: action]
        )

        #expect(decision.effect == .none)
        #expect(decision.handling == .consumeIfLoopOpens)
    }

    @Test func repeatableActionActivatesOnAutorepeat() throws {
        let action = WindowAction(.larger)
        let decision = resolve(
            eventType: .keyDown,
            isRepeat: true,
            pressedKeys: [keyA],
            actions: [[keyA]: action]
        )

        try expectOpen(decision.effect, action: action, overridesDelayAction: true)
        #expect(decision.handling == .consumeIfLoopOpens)
    }

    @Test func bypassActionActivatesWithoutTheTriggerKey() throws {
        let action = WindowAction(.rightHalf)
        let decision = resolve(
            eventType: .keyDown,
            pressedKeys: [keyA],
            modifierKeys: [],
            isLoopOpen: false,
            bypassedActions: [[keyA]: action]
        )

        try expectOpen(decision.effect, action: action, overridesDelayAction: true)
        #expect(decision.handling == .consumeIfLoopOpens)
    }

    @Test func bypassActionHoldingTheTriggerKeyActivates() throws {
        let action = WindowAction(.rightHalf)
        let decision = resolve(
            eventType: .keyDown,
            pressedKeys: [keyA],
            isLoopOpen: false,
            bypassedActions: [triggerKey.union([keyA]): action]
        )

        try expectOpen(decision.effect, action: action, overridesDelayAction: true)
        #expect(decision.handling == .consumeIfLoopOpens)
    }

    @Test func sideIndependentTriggerAcceptsTheOppositeModifierSide() throws {
        let action = WindowAction(.leftHalf)
        let decision = resolve(
            eventType: .keyDown,
            pressedKeys: [keyA],
            modifierKeys: [.kVK_RightControl],
            isSideDependent: false,
            actions: [[keyA]: action]
        )

        try expectOpen(decision.effect, action: action, overridesDelayAction: true)
        #expect(decision.handling == .consumeIfLoopOpens)
    }

    @Test func sideDependentTriggerRejectsTheOppositeModifierSide() {
        let action = WindowAction(.leftHalf)
        let decision = resolve(
            eventType: .keyDown,
            pressedKeys: [keyA],
            modifierKeys: [.kVK_RightControl],
            isSideDependent: true,
            actions: [[keyA]: action]
        )

        #expect(decision.effect == .close(force: false))
        #expect(decision.handling == .forward)
    }

    @Test func escapeForceClosesAnOpenSession() {
        let decision = resolve(
            eventType: .keyDown,
            pressedKeys: [.kVK_Escape]
        )

        #expect(decision.effect == .close(force: true))
        #expect(decision.handling == .consume)
    }

    @Test func triggerReleaseGracefullyClosesAnOpenSession() {
        let decision = resolve(
            eventType: .flagsChanged,
            pressedKeys: [],
            modifierKeys: []
        )

        #expect(decision.effect == .close(force: false))
        #expect(decision.handling == .forward)
    }

    @Test func triggerAloneOpensWithoutASelectedAction() throws {
        let decision = resolve(
            eventType: .flagsChanged,
            pressedKeys: [],
            isLoopOpen: false
        )

        let opened = try #require(openEffect(decision.effect))
        #expect(opened.action.direction == .noSelection)
        #expect(opened.overridesDelayAction)
        #expect(decision.handling == .opening)
    }

    @Test func releasingTheLastModifierNotifiesTheDoubleClickTimer() {
        let decision = resolve(
            eventType: .modifierUp,
            pressedKeys: [],
            modifierKeys: [],
            isLoopOpen: false
        )

        #expect(decision.effect == .close(force: false))
        #expect(decision.handling == .forward)
        #expect(decision.notifyDoubleClickKeyUp)
    }

    @Test func doublePressCanReleaseTheBypassModifierBeforeTheKey() {
        let chord: Set<CGKeyCode> = [.kVK_Control, .kVK_Return]
        let action = WindowAction(.center)
        let pressed = resolve(
            eventType: .keyDown, pressedKeys: [.kVK_Return], isLoopOpen: false, bypassedActions: [chord: action]
        )
        let modifierUp = resolve(
            eventType: .modifierUp, pressedKeys: [.kVK_Return], modifierKeys: [], isLoopOpen: false
        )
        let keyUp = resolve(eventType: .keyUp, pressedKeys: [], modifierKeys: [], isLoopOpen: false)

        #expect(pressed.isBypassedKeybind)
        #expect(modifierUp.effect == .close(force: false))
        #expect(!modifierUp.notifyDoubleClickKeyUp)
        #expect(keyUp.effect == .none)
        #expect(keyUp.notifyDoubleClickKeyUp)
    }

    @Test func releasingFnDoesNotLeaveTheTranslatedKeyPressed() {
        var pressed = KeybindTrigger.PressedKeys()
        pressed.press(.kVK_Home, as: .kVK_LeftArrow, isRepeat: false)
        #expect(pressed.keys == [.kVK_LeftArrow])
        pressed.release(.kVK_Home)
        #expect(pressed.keys.isEmpty)

        pressed.press(.kVK_Home, as: .kVK_LeftArrow, isRepeat: false)
        pressed.press(.kVK_LeftArrow, as: .kVK_LeftArrow, isRepeat: true)
        pressed.release(.kVK_LeftArrow)
        #expect(pressed.keys.isEmpty)
    }

    @Test func autorepeatsFollowTheConsumedPhysicalPressUntilRelease() {
        var pressed = KeybindTrigger.PressedKeys()
        pressed.press(.kVK_Home, as: .kVK_LeftArrow, isRepeat: false)
        #expect(!pressed.wasConsumed(.kVK_Home))
        pressed.markConsumed(.kVK_Home)
        #expect(pressed.wasConsumed(.kVK_LeftArrow))
        #expect(!pressed.wasConsumed(.kVK_RightArrow))

        pressed.release(.kVK_LeftArrow)
        pressed.press(.kVK_Home, as: .kVK_Home, isRepeat: false)
        #expect(!pressed.wasConsumed(.kVK_Home))
    }

    @Test func releasingAnExtraModifierDoesNotRunTheRemainingBypassChord() {
        let decision = resolve(
            eventType: .modifierUp,
            pressedKeys: [.kVK_Return],
            modifierKeys: [.kVK_Control],
            isLoopOpen: false,
            bypassedActions: [[.kVK_Control, .kVK_Return]: WindowAction(.maximize)]
        )

        #expect(decision.effect == .none)
        #expect(decision.handling == .forward)
    }

    @Test func escapeCancelsTheKeybindWhileLoopIsOpening() {
        let decision = resolve(
            eventType: .keyDown,
            pressedKeys: [.kVK_Escape],
            modifierKeys: [],
            isLoopOpen: false,
            isOpeningFromKeybind: true
        )

        #expect(decision.effect == .close(force: true))
        #expect(decision.handling == .consume)
    }

    /// Logi Options+ presses modifiers alone as one repeating key-down with a placeholder keycode, then releases them with a flagsChanged
    @Test func placeholderKeyWithTriggerModifiersOpensWithoutASelectedAction() throws {
        var pressed = KeybindTrigger.PressedKeys()
        pressed.press(.kVK_Placeholder, as: .kVK_Placeholder, isRepeat: true)
        #expect(pressed.keys.isEmpty)

        let opened = resolve(
            eventType: .keyDown,
            isRepeat: true,
            pressedKeys: pressed.keys,
            isLoopOpen: false
        )
        let open = try #require(openEffect(opened.effect))
        #expect(open.action.direction == .noSelection)
        #expect(opened.handling == .opening)

        pressed.release(.kVK_Placeholder)
        let released = resolve(
            eventType: .modifierUp,
            pressedKeys: pressed.keys,
            modifierKeys: []
        )
        #expect(released.effect == .close(force: false))
    }

    @Test func placeholderKeyDoesNotBlockAHeldKeybind() throws {
        let action = WindowAction(.leftHalf)
        var pressed = KeybindTrigger.PressedKeys()
        pressed.press(.kVK_Placeholder, as: .kVK_Placeholder, isRepeat: true)
        pressed.press(keyA, as: keyA, isRepeat: false)

        let decision = resolve(eventType: .keyDown, pressedKeys: pressed.keys, actions: [[keyA]: action])
        try expectOpen(decision.effect, action: action, overridesDelayAction: true)
    }

    private func resolve(
        eventType: KeybindResolver.EventType,
        isRepeat: Bool = false,
        pressedKeys: Set<CGKeyCode>,
        modifierKeys: Set<CGKeyCode>? = nil,
        isSideDependent: Bool = false,
        isLoopOpen: Bool = true,
        isOpeningFromKeybind: Bool = false,
        actions: [Set<CGKeyCode>: WindowAction] = [:],
        bypassedActions: [Set<CGKeyCode>: WindowAction] = [:]
    ) -> KeybindResolver.Decision {
        KeybindResolver.resolve(
            .init(
                eventType: eventType,
                isRepeat: isRepeat,
                pressedKeys: pressedKeys,
                modifierKeys: modifierKeys ?? triggerKey,
                trigger: .init(
                    keys: triggerKey,
                    isSideDependent: isSideDependent
                ),
                isLoopOpen: isLoopOpen,
                isOpeningFromKeybind: isOpeningFromKeybind,
                actionsByKeybind: actions,
                bypassedActionsByKeybind: bypassedActions
            )
        )
    }

    private func expectOpen(
        _ effect: KeybindResolver.Effect,
        action expectedAction: WindowAction,
        overridesDelayAction: Bool
    ) throws {
        let open = try #require(openEffect(effect))
        #expect(open.action.id == expectedAction.id)
        #expect(open.overridesDelayAction == overridesDelayAction)
    }

    @Test func oppositeSideModifierPairsBothDirectionsAndLeavesOtherKeysAlone() {
        let pairs: [(CGKeyCode, CGKeyCode)] = [
            (.kVK_Shift, .kVK_RightShift),
            (.kVK_Command, .kVK_RightCommand),
            (.kVK_Option, .kVK_RightOption),
            (.kVK_Control, .kVK_RightControl),
        ]
        for (base, right) in pairs {
            #expect(base.oppositeSideModifier == right)
            #expect(right.oppositeSideModifier == base)
            #expect(right.baseModifier == base)
        }
        let fn: CGKeyCode = .kVK_Function
        let arrow: CGKeyCode = .kVK_LeftArrow
        #expect(fn.oppositeSideModifier == fn)
        #expect(arrow.oppositeSideModifier == arrow)
    }

    private func openEffect(
        _ effect: KeybindResolver.Effect
    ) -> (action: WindowAction, overridesDelayAction: Bool)? {
        guard case let .open(action, overridesDelayAction) = effect else {
            return nil
        }
        return (action, overridesDelayAction)
    }
}
