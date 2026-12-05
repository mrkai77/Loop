//
//  KeybindConflictTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-11-22.
//

import CoreGraphics
@testable import Loop
import Testing

struct KeybindConflictTests {
    private let triggerKey: Set<CGKeyCode> = [.kVK_Function]

    @Test func keybindsWithTheSameKeysAllConflict() {
        let first = Keybind(keys: [.kVK_Return], target: .action(WindowAction(.maximize)))
        let second = Keybind(keys: [.kVK_Return], target: .action(WindowAction(.center)))
        let other = Keybind(keys: [.kVK_LeftArrow], target: .action(WindowAction(.leftHalf)))

        let snapshot = WindowActionCache.snapshot(
            linkResolver: BindingLinkResolver(keybinds: [first, second, other], gestures: [], radialMenuActions: []),
            triggerKey: triggerKey,
            cycleBackwardsOnShiftPressed: false
        )

        #expect(Keybind.conflictingIDs(in: [first, second, other], triggerKey: triggerKey) == [first.id, second.id])
        #expect(Set(snapshot.actionsByKeybind.keys) == [other.keys])
    }

    @Test func bypassingTheTriggerKeyCountsTheTriggerKeyAsPartOfTheKeys() {
        let normal = Keybind(keys: [.kVK_Return], target: .action(WindowAction(.maximize)))
        var bypassed = Keybind(keys: [.kVK_Function, .kVK_Return], target: .action(WindowAction(.center)))
        bypassed.bypassTriggerKey = true
        var bypassedWithoutTrigger = Keybind(keys: [.kVK_Return], target: .action(WindowAction(.leftHalf)))
        bypassedWithoutTrigger.bypassTriggerKey = true

        #expect(Keybind.conflictingIDs(in: [normal, bypassed, bypassedWithoutTrigger], triggerKey: triggerKey) == [normal.id, bypassed.id])
    }

    @Test func keybindsSkippingASideDependentTriggerRunFromItsOtherSide() {
        let normal = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        var bypassed = Keybind(keys: [.kVK_Control, .kVK_ANSI_A], target: .action(WindowAction(.center)))
        bypassed.bypassTriggerKey = true

        #expect(Keybind.conflictingIDs(in: [normal, bypassed], triggerKey: [.kVK_Control], isTriggerSideDependent: true).isEmpty)
        #expect(Keybind.conflictingIDs(in: [normal, bypassed], triggerKey: [.kVK_Control], isTriggerSideDependent: false) == [normal.id, bypassed.id])
        #expect(Keybind.conflictingIDs(in: [normal, bypassed], triggerKey: [.kVK_RightControl], isTriggerSideDependent: false) == [normal.id, bypassed.id])
    }

    @Test func oppositeModifierCanBePartOfAnActionWithASideDependentTrigger() {
        let first = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let second = Keybind(keys: [.kVK_Control, .kVK_ANSI_A], target: .action(WindowAction(.center)))
        let snapshot = WindowActionCache.snapshot(
            linkResolver: BindingLinkResolver(keybinds: [first, second], gestures: [], radialMenuActions: []),
            triggerKey: [.kVK_Control],
            isTriggerSideDependent: true,
            cycleBackwardsOnShiftPressed: false
        )

        #expect(snapshot.actionsByKeybind[first.keys]?.id == first.id)
        #expect(snapshot.actionsByKeybind[second.keys]?.id == second.id)
    }

    @Test func keybindsWithoutKeysDontConflict() {
        let keybinds = [Keybind(target: .action(WindowAction(.maximize))), Keybind(target: .action(WindowAction(.center)))]

        #expect(Keybind.conflictingIDs(in: keybinds, triggerKey: triggerKey).isEmpty)
    }

    @Test func changingTheTriggerKeepsTheShortcutThatStillMatches() {
        let plain = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.center)))
        let shifted = Keybind(keys: [.kVK_Shift, .kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let resolver = BindingLinkResolver(keybinds: [plain, shifted], gestures: [], radialMenuActions: [])
        let snapshot = WindowActionCache.snapshot(
            linkResolver: resolver, triggerKey: [.kVK_Shift], isTriggerSideDependent: false, cycleBackwardsOnShiftPressed: true
        )

        #expect(snapshot.actionsByKeybind[plain.keys]?.id == plain.id)
        #expect(snapshot.actionsByKeybind[shifted.keys] == nil)
        #expect(Keybind.conflictingIDs(in: [plain, shifted], triggerKey: [.kVK_Shift], isTriggerSideDependent: false).isEmpty)
    }

    @Test func keybindsOfOnlyModifiersArentSetAndDontRun() {
        var modifiers = Keybind(keys: [.kVK_Command, .kVK_Shift], target: .action(WindowAction(.maximize)))
        modifiers.bypassTriggerKey = true
        let snapshot = WindowActionCache.snapshot(
            linkResolver: BindingLinkResolver(keybinds: [modifiers, modifiers], gestures: [], radialMenuActions: []),
            triggerKey: triggerKey,
            cycleBackwardsOnShiftPressed: false
        )

        #expect(!modifiers.isAssigned)
        #expect(snapshot.bypassedActionsByKeybind.isEmpty)
        #expect(Keybind.conflictingIDs(in: [modifiers, modifiers], triggerKey: triggerKey).isEmpty)
    }
}
