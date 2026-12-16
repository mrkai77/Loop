//
//  KeybindsFileTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-11-23.
//

import CoreGraphics
import Foundation
@testable import Loop
import Testing

struct KeybindsFileTests {
    @Test(arguments: [
        #"{ "direction": "Center" }"#,
        #"{ "direction": "Center", "keybind": null }"#
    ])
    func malformedFilesMustContainKeysForEveryAction(row: String) {
        let decoder = Keybind.fileDecoder()
        #expect(throws: DecodingError.self) {
            try decoder.decode(SavedKeybindsFormat.self, from: Data(#"{ "actions": [\#(row)] }"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode([Keybind].self, from: Data("[\(row)]".utf8))
        }
    }

    @Test func explicitEmptyKeysStillImport() throws {
        let row = #"{ "direction": "Center", "keybind": [] }"#
        let decoder = Keybind.fileDecoder()
        let current = try decoder.decode(SavedKeybindsFormat.self, from: Data(#"{ "actions": [\#(row)] }"#.utf8))
        let legacy = try decoder.decode([Keybind].self, from: Data("[\(row)]".utf8))
        #expect(current.actions.map(\.keys) == [[]])
        #expect(legacy.map(\.keys) == [[]])
    }

    /// What older versions require of each keybind in a file
    private struct OlderVersionAction: Decodable {
        let direction: String
        let keybind: Set<CGKeyCode>
        let cycle: [OlderVersionAction]?
    }

    private func roundTrip(_ keybind: Keybind) throws -> (json: String, keybind: Keybind) {
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [keybind])
        let data = try JSONEncoder().encode(file)
        let decoded = try JSONDecoder().decode(SavedKeybindsFormat.self, from: data)
        return try (String(decoding: data, as: UTF8.self), #require(decoded.importedKeybinds().first))
    }

    @Test func keybindsWithoutTheTriggerKeyKeepRunningWithoutIt() throws {
        let keys: Set<CGKeyCode> = [.kVK_Command, .kVK_Option, .kVK_LeftArrow]
        let (json, keybind) = try roundTrip(Keybind(keys: keys, bypassTriggerKey: true, target: .action(WindowAction(.leftHalf))))

        #expect(json.contains("\"bypassTriggerKey\":true"))
        #expect(keybind.keys == keys)
        #expect(keybind.bypassTriggerKey == true)
        #expect(keybind.target.action?.direction == .leftHalf)
    }

    @Test func importedKeybindsGetNewIDs() throws {
        let original = Keybind(keys: [.kVK_Return], target: .action(WindowAction("Halves", cycle: [.init(.leftHalf)])))
        let (_, imported) = try roundTrip(original)

        #expect(imported.id != original.id)
        #expect(imported.target.action?.cycle?.first?.id != original.target.action?.cycle?.first?.id)
    }

    @Test func linksAreExportedAsTheActionsTheyRun() {
        let gesture = GestureBinding(kind: .swipeUp, action: .singleAction(.action(WindowAction(.topHalf))))
        let link = BindingLink(.gesture, id: gesture.id.uuidString)
        var cycle = WindowAction("Mixed", cycle: [WindowAction(.leftHalf)])
        cycle.cycle?.append(CycleStep(target: .link(link)))
        let keybinds = [
            Keybind(configID: "to-gesture", keys: [.kVK_ANSI_G], target: .link(link)),
            Keybind(keys: [.kVK_ANSI_M], target: .action(cycle))
        ]

        let file = SavedKeybindsFormat.generate(
            from: keybinds,
            triggerKey: [.kVK_Function],
            resolver: BindingLinkResolver(keybinds: keybinds, gestures: [gesture], radialMenuActions: [])
        )

        #expect(file.actions[0].target.action?.direction == .topHalf)
        #expect(file.actions[0].configID == "to-gesture")
        #expect(file.actions[1].target.action?.cycle?.allSatisfy { $0.target.link == nil } == true)
        #expect(file.actions[1].target.action?.cycleActions?.map(\.direction) == [.leftHalf, .topHalf])
    }

    @Test func exportedLinkedKeybindKeepsItsDerivedID() {
        let source = GestureBinding(kind: .swipeUp, action: .singleAction(.action(WindowAction(.center))))
        let keybind = Keybind(keys: [.kVK_ANSI_A], target: .link(BindingLink(.gesture, id: source.id.uuidString)))
        let resolver = BindingLinkResolver(keybinds: [keybind], gestures: [source], radialMenuActions: [])
        let file = SavedKeybindsFormat.generate(from: [keybind], triggerKey: [.kVK_Function], resolver: resolver)
        let imported = file.importedKeybinds()

        #expect(imported.first?.target.action?.direction == .center)
        #expect(imported.first?.configID == "link")
    }

    @Test func importsKeepConfigIDsThatAreValidAndFree() {
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [
            Keybind(configID: "taken", target: .action(WindowAction(.maximize))),
            Keybind(configID: "free", target: .action(WindowAction(.center))),
            Keybind(configID: "free", target: .action(WindowAction(.leftHalf))),
            Keybind(configID: "My Link", target: .action(WindowAction(.bottomHalf))),
            Keybind(configID: "Upper", target: .action(WindowAction(.topHalf))),
            Keybind(configID: "right-half", target: .action(WindowAction(.rightHalf)))
        ])
        // The second has no config ID, so the CLI calls it `right-half`
        let existing = [
            Keybind(configID: "taken", target: .action(WindowAction(.rightHalf))),
            Keybind(target: .action(WindowAction(.rightHalf)))
        ]

        #expect(file.importedKeybinds(keepingConfigIDsNotIn: existing).map(\.configID) == [nil, "free", nil, nil, "upper", nil])
    }

    @Test func mergingPreservesExistingChordsAndReservesDanglingLinkIDs() {
        let existing = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.custom, name: "Portrait")))
        let slot = RadialMenuBinding(target: .link(BindingLink(.keybind, id: "missing")))
        let resolver = BindingLinkResolver(keybinds: [existing], gestures: [], radialMenuActions: [slot])
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [
            Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.custom, name: "Wide"))),
            Keybind(configID: "missing", keys: [.kVK_ANSI_B], target: .action(WindowAction(.center))),
            Keybind(keys: [.kVK_ANSI_B], target: .action(WindowAction(.maximize)))
        ])

        let merged = file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Function], isTriggerSideDependent: false)
        #expect(merged.map(\.keys) == [[.kVK_ANSI_B]])
        #expect(merged.first?.target.action?.direction == .center)
        #expect(merged.first?.configID == nil)
    }

    @Test func replacingPreservesLiveLinkIDsAndReservesDanglingOnes() {
        let existing = Keybind(configID: "live", keys: [.kVK_ANSI_A])
        let slots = ["live", "missing"].map { RadialMenuBinding(target: .link(BindingLink(.keybind, id: $0))) }
        let resolver = BindingLinkResolver(keybinds: [existing], gestures: [], radialMenuActions: slots)
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [
            Keybind(configID: "live", keys: [.kVK_ANSI_A]),
            Keybind(configID: "missing", keys: [.kVK_ANSI_B])
        ])

        #expect(file.keybindsToReplace(with: resolver).map(\.configID) == ["live", nil])
    }

    @Test func mergeDoesNotShadowAnExistingBypassChordOnTheTriggerSide() {
        let bypass = Keybind(keys: [.kVK_Control, .kVK_ANSI_A], bypassTriggerKey: true, target: .action(WindowAction(.center)))
        let resolver = BindingLinkResolver(keybinds: [bypass], gestures: [], radialMenuActions: [])
        let imported = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [imported])

        #expect(file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Control], isTriggerSideDependent: true).isEmpty)
    }

    @Test func disabledBypassKeybindsDoNotBlockAnImport() {
        let keys: Set<CGKeyCode> = [.kVK_Control, .kVK_ANSI_A]
        let bypasses = [
            Keybind(keys: keys, bypassTriggerKey: true, target: .action(WindowAction(.center))),
            Keybind(keys: keys, bypassTriggerKey: true, target: .action(WindowAction(.leftHalf)))
        ]
        let resolver = BindingLinkResolver(keybinds: bypasses, gestures: [], radialMenuActions: [])
        let imported = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [imported])
        let merged = file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Control], isTriggerSideDependent: true)

        #expect(merged.map(\.keys) == [imported.keys])
    }

    @Test func mergingSkipsAssignedKeybindsThatCannotMatchTheCurrentTrigger() {
        let optionA = Keybind(keys: [.kVK_Option, .kVK_ANSI_A], target: .action(WindowAction(.leftHalf)))
        let commandA = Keybind(keys: [.kVK_Command, .kVK_ANSI_A], target: .action(WindowAction(.rightHalf)))
        let unassigned = Keybind(target: .action(WindowAction(.center)))
        let file = SavedKeybindsFormat(version: nil, triggerKey: [.kVK_Function], actions: [optionA, commandA, unassigned])
        let resolver = BindingLinkResolver(keybinds: [], gestures: [], radialMenuActions: [])

        let merged = file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Command], isTriggerSideDependent: false)
        #expect(merged.map(\.keys) == [optionA.keys, unassigned.keys])
    }

    @Test func sideDependentKeybindsCanCoexistInEitherImportOrder() {
        let bypass = Keybind(keys: [.kVK_Control, .kVK_ANSI_A], bypassTriggerKey: true, target: .action(WindowAction(.center)))
        let normal = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let existing = Keybind(keys: [.kVK_ANSI_B], target: .action(WindowAction(.leftHalf)))
        let resolver = BindingLinkResolver(keybinds: [existing], gestures: [], radialMenuActions: [])

        for actions in [[bypass, normal], [normal, bypass]] {
            let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: actions)
            let merged = file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Control], isTriggerSideDependent: true)
            #expect(merged.map(\.keys) == actions.map(\.keys))
        }
    }

    @Test func mergingACycleKeepsTheExistingShiftShortcut() throws {
        let bypass = Keybind(keys: [.kVK_Function, .kVK_Shift, .kVK_ANSI_A], bypassTriggerKey: true, target: .action(WindowAction(.center)))
        let cycle = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction([.init(.leftHalf), .init(.rightHalf)])))
        let resolver = BindingLinkResolver(keybinds: [bypass], gestures: [], radialMenuActions: [])
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [cycle])
        let imported = try #require(file.keybindsToMerge(
            with: resolver, triggerKey: [.kVK_Function], isTriggerSideDependent: false, cycleBackwardsOnShiftPressed: true
        ).first)
        let snapshot = WindowActionCache.snapshot(
            linkResolver: BindingLinkResolver(keybinds: [bypass, imported], gestures: [], radialMenuActions: []),
            triggerKey: [.kVK_Function], isTriggerSideDependent: false, cycleBackwardsOnShiftPressed: true
        )
        #expect(snapshot.actionsByKeybind[cycle.keys]?.direction == .cycle)
        #expect(snapshot.actionsByKeybind[[.kVK_Shift, .kVK_ANSI_A]] == nil)
        #expect(snapshot.bypassedActionsByKeybind[bypass.keys]?.id == bypass.id)
    }

    @Test func mergingAKeybindKeepsTheExistingBackwardCycle() {
        let cycle = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction([.init(.leftHalf), .init(.rightHalf)])))
        let bypass = Keybind(keys: [.kVK_Function, .kVK_Shift, .kVK_ANSI_A], bypassTriggerKey: true, target: .action(WindowAction(.center)))
        let resolver = BindingLinkResolver(keybinds: [cycle], gestures: [], radialMenuActions: [])
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [bypass])

        #expect(file.keybindsToMerge(
            with: resolver, triggerKey: [.kVK_Function], isTriggerSideDependent: false, cycleBackwardsOnShiftPressed: true
        ).isEmpty)
    }

    @Test func importedCycleStepsFollowTheFileWhenAConfigIDIsAlreadyInUse() {
        let existing = Keybind(configID: "shared", keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let importedAction = Keybind(configID: "Shared", keys: [.kVK_ANSI_B], target: .action(WindowAction(.center)))
        var cycle = WindowAction(cycle: [])
        cycle.cycle = [CycleStep(target: .link(BindingLink(.keybind, id: "shared")))]
        let importedCycle = Keybind(keys: [.kVK_ANSI_C], target: .action(cycle))
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [importedAction, importedCycle])
        let resolver = BindingLinkResolver(keybinds: [existing], gestures: [], radialMenuActions: [])
        let merged = file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Function], isTriggerSideDependent: false)
        let mergedResolver = BindingLinkResolver(keybinds: [existing] + merged, gestures: [], radialMenuActions: [])

        #expect(merged.first?.configID == nil)
        #expect(merged.last?.resolvedAction(with: mergedResolver)?.cycleActions?.map(\.direction) == [.center])

        var existingConflict = existing
        existingConflict.keys = importedAction.keys
        let conflictingResolver = BindingLinkResolver(keybinds: [existingConflict], gestures: [], radialMenuActions: [])
        let withoutConflict = file.keybindsToMerge(
            with: conflictingResolver, triggerKey: [.kVK_Function], isTriggerSideDependent: false
        )
        #expect(withoutConflict.count == 1)
        #expect(withoutConflict.first?.target.action?.cycleActions?.map(\.direction) == [.center])
    }

    @Test @MainActor func mergingPreservesAnExistingDerivedID() {
        let unnamed = Keybind(keys: [.kVK_ANSI_A], target: .action(WindowAction(.maximize)))
        let slot = RadialMenuBinding(target: .link(BindingLink(.keybind, id: "maximize")))
        let resolver = BindingLinkResolver(keybinds: [unnamed], gestures: [], radialMenuActions: [slot])
        let file = SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [
            Keybind(configID: "maximize-2", keys: [.kVK_ANSI_B], target: .action(WindowAction(.center))),
            Keybind(configID: "external", keys: [.kVK_ANSI_C], target: .action(WindowAction(.maximize)))
        ])
        let new = file.keybindsToMerge(with: resolver, triggerKey: [.kVK_Function], isTriggerSideDependent: false)
        let catalog = LoopAutomationCatalog(
            resolver: BindingLinkResolver(keybinds: resolver.keybinds + new, gestures: [], radialMenuActions: [slot]),
            triggerKey: [.kVK_Function]
        )

        #expect(new.map(\.configID) == [nil, "external"])
        #expect(catalog.binding(of: .keybind, id: "maximize-2")?.identity == unnamed.identity)
    }

    @Test func filesFromOlderVersionsUseTheTriggerKey() throws {
        let json = #"{"actions":[{"direction":"Maximize","keybind":[36]}]}"#
        let keybind = try #require(JSONDecoder().decode(SavedKeybindsFormat.self, from: Data(json.utf8)).importedKeybinds().first)

        #expect(keybind.keys == [.kVK_Return])
        #expect(keybind.bypassTriggerKey != true)
    }

    @Test func olderVersionsReadNewFiles() throws {
        let cycle = Keybind(keys: [.kVK_UpArrow], target: .action(WindowAction("Top", cycle: [.init(.topHalf), .init(.topThird)])))
        let data = try JSONEncoder().encode(SavedKeybindsFormat(version: nil, triggerKey: nil, actions: [cycle]))

        struct OlderVersionFile: Decodable { let actions: [OlderVersionAction] }
        let action = try #require(JSONDecoder().decode(OlderVersionFile.self, from: data).actions.first)

        #expect(action.keybind == [.kVK_UpArrow])
        #expect(action.cycle?.map(\.direction) == ["TopHalf", "TopThird"])
    }

    @Test func rectangleShortcutsImportAsTheirLoopActions() throws {
        let json = #"""
        {"shortcuts": {
            "topLeft": {"keyCode": 32, "modifierFlags": 786432},
            "topRight": {"keyCode": 34, "modifierFlags": 786432},
            "bottomLeft": {"keyCode": 38, "modifierFlags": 786432},
            "bottomRight": {"keyCode": 40, "modifierFlags": 786432},
            "leftHalf": {"keyCode": 123, "modifierFlags": 786432},
            "firstThird": {"keyCode": 2, "modifierFlags": 786432}
        }}
        """#
        let keybinds = try RectangleTranslationLayer.importKeybinds(from: Data(json.utf8))
        let directions = Dictionary(uniqueKeysWithValues: keybinds.compactMap { keybind in
            keybind.target.action.map { (Array(keybind.keys)[0], $0.direction) }
        })

        #expect(directions == [
            32: .topLeftQuarter,
            34: .topRightQuarter,
            38: .bottomLeftQuarter,
            40: .bottomRightQuarter,
            123: .leftHalf
        ])
    }
}
