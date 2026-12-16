//
//  BindingLinkTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-11-22.
//

import CoreGraphics
import Foundation
@testable import Loop
import Testing

struct BindingLinkTests {
    @Test func frameEditsKeepChangesFromAnotherEditor() {
        var original = WindowAction(.custom)
        original.fillDefaults()
        var resized = original
        resized.width = 50
        var renamed = original
        renamed.name = "Portrait"

        let saved = resized.applyingFrameEdits(from: original, to: renamed)
        #expect(saved.width == 50)
        #expect(saved.name == "Portrait")
    }

    @Test func switchingToStashUsesAnEdgeWithoutChangingTheCustomAnchor() {
        var action = WindowAction(.custom)
        action.fillDefaults()
        #expect(action.anchor == .center)
        action.pick(.stash)
        #expect(action.stashAnchor == .topLeft)
        #expect(action.stashEdge == .left)

        action.pick(.custom)
        #expect(action.anchor == .center)
        action.anchor = .bottom
        action.pick(.stash)
        #expect(action.stashEdge == .bottom)
    }

    @Test func uuidShapedConfigIDsSurviveEncodingAndLegacyDecoding() throws {
        let configID = "a0b1c2d3-e4f5-4678-9abc-def012345678"
        let keybind = Keybind(configID: configID, target: .action(WindowAction(.center)))
        let resolver = BindingLinkResolver(keybinds: [keybind], gestures: [], radialMenuActions: [])
        let target = BindingTarget.link(BindingLink(.keybind, id: configID))
        let encoded = try JSONEncoder().encode(target)
        let decoded = try JSONDecoder().decode(BindingTarget.self, from: encoded)

        #expect(String(decoding: encoded, as: UTF8.self).contains("keybindReference"))
        #expect(decoded.link?.id == configID)
        #expect(decoded.resolvedAction(with: resolver)?.direction == .center)
        #expect(resolver.identity(of: BindingLink(.keybind, id: configID.uppercased())) == keybind.identity)
    }

    private let maximize = Keybind(keys: [.kVK_Return], target: .action(WindowAction(.maximize)))
    private let swipe = GestureBinding(kind: .swipeUp, action: .singleAction(.action(WindowAction(.topHalf))))
    private let radialGesture = GestureBinding(kind: .radialMenu, action: .radialMenuActions)
    private let slot = RadialMenuBinding(target: .action(WindowAction(.bottomHalf)))

    private func resolver(keybinds: [Keybind] = [], gestures: [GestureBinding] = [], radialMenuActions: [RadialMenuBinding] = []) -> BindingLinkResolver {
        BindingLinkResolver(keybinds: keybinds, gestures: gestures, radialMenuActions: radialMenuActions)
    }

    private func keybind(linkingTo link: BindingLink, keys: Set<CGKeyCode> = [.kVK_ANSI_L]) -> Keybind {
        Keybind(keys: keys, target: .link(link))
    }

    private func link<Binding: ActionBinding>(to binding: Binding) -> BindingLink {
        BindingLink(Binding.bindingKind, id: binding.id.uuidString)
    }

    @Test func linksFindBindingsByTheirConfigID() {
        var named = swipe
        named.configID = "swipe-up"
        let resolver = resolver(gestures: [named])

        #expect(resolver.resolvedAction(for: BindingLink(.gesture, id: "swipe-up"))?.direction == .topHalf)
        #expect(resolver.identity(of: BindingLink(.gesture, id: "swipe-up")) == named.identity)
        #expect(resolver.resolvedAction(for: BindingLink(.keybind, id: "swipe-up")) == nil)
    }

    @Test func linksOnlyResolveToABindingThatHoldsAnAction() {
        let toGesture = keybind(linkingTo: link(to: swipe))
        let toKeybind = RadialMenuBinding(target: .link(link(to: toGesture)))
        let resolver = resolver(keybinds: [toGesture], gestures: [swipe], radialMenuActions: [toKeybind])

        #expect(toGesture.resolvedAction(with: resolver)?.direction == .topHalf)
        #expect(resolver.resolvedAction(for: link(to: toKeybind)) == nil)
        #expect(!resolver.canBeLinked(toGesture.identity))
    }

    @Test func linksToABindingThatLinksElsewhereCanFollowIt() {
        let toKeybind = RadialMenuBinding(target: .link(link(to: maximize)))
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle?.append(CycleStep(target: .link(link(to: maximize))))
        let resolver = resolver(keybinds: [maximize], gestures: [swipe], radialMenuActions: [toKeybind])

        let relinked = toKeybind.target.relinking(maximize.identity, to: link(to: swipe), from: toKeybind.identity, with: resolver)
        #expect(relinked?.link == link(to: swipe))
        let relinkedCycle = BindingTarget.action(cycle).relinking(maximize.identity, to: link(to: swipe), from: BindingIdentity(kind: .keybind, id: cycle.id), with: resolver)
        #expect(relinkedCycle?.action?.cycle?.map(\.target.link) == [nil, link(to: swipe)])
        #expect(slot.target.relinking(maximize.identity, to: link(to: swipe), from: slot.identity, with: resolver) == nil)
    }

    @Test func linksThatCantFollowKeepWhatTheyRan() {
        let toKeybind = RadialMenuBinding(target: .link(link(to: maximize)))
        let halves = GestureBinding(kind: .swipeDown, action: .singleAction(.action(WindowAction("Halves", cycle: [WindowAction(.leftHalf)]))))
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle?.append(CycleStep(target: .link(link(to: maximize))))
        let resolver = resolver(keybinds: [maximize], gestures: [halves], radialMenuActions: [toKeybind, slot])

        // Bindings don't link to their own kind
        let toSlot = toKeybind.target.relinking(maximize.identity, to: link(to: slot), from: toKeybind.identity, with: resolver)
        #expect(toSlot?.action?.direction == .maximize)
        #expect(toSlot?.action?.id != maximize.id)

        // Cycles don't nest
        let toCycle = BindingTarget.action(cycle).relinking(maximize.identity, to: link(to: halves), from: BindingIdentity(kind: .keybind, id: cycle.id), with: resolver)
        #expect(toCycle?.action?.cycle?.map(\.target.link) == [nil, nil])
        #expect(toCycle?.action?.cycle?.last?.target.action?.direction == .maximize)
    }

    @Test func changingACycleStepSourceRequiresConfirmation() throws {
        let linked = GestureBinding(kind: .swipeUp, action: .singleAction(.link(link(to: maximize))))
        let normalLinkResolver = resolver(keybinds: [maximize], gestures: [linked])
        #expect(!normalLinkResolver.wouldUnlinkCycleSteps(picking: .cycle, for: maximize.target, owner: maximize.identity))

        var action = WindowAction(cycle: [])
        action.cycle = [CycleStep(target: .link(link(to: maximize)))]
        let cycle = Keybind(target: .action(action))
        let cycleLinkResolver = resolver(keybinds: [maximize, cycle], gestures: [linked])
        #expect(cycleLinkResolver.wouldUnlinkCycleSteps(picking: .cycle, for: maximize.target, owner: maximize.identity))
        #expect(cycleLinkResolver.wouldUnlinkCycleSteps(picking: .moveLeft, for: maximize.target, owner: maximize.identity))
        #expect(!cycleLinkResolver.wouldUnlinkCycleSteps(picking: .center, for: maximize.target, owner: maximize.identity))

        let target = try #require(linked.bindingTarget)
        #expect(cycleLinkResolver.wouldUnlinkCycleSteps(picking: .cycle, for: target, owner: linked.identity))
    }

    @Test func dormantCycleStepsCannotBeRetargetedToTheirOwner() {
        var action = WindowAction(cycle: [WindowAction(.center)])
        action.cycle?.append(CycleStep(target: .link(link(to: maximize))))
        action.pick(.center)
        var owner = swipe
        _ = owner.setTarget(.action(action))
        let resolver = resolver(keybinds: [maximize], gestures: [owner])

        let relinked = owner.bindingTarget?.relinking(maximize.identity, to: link(to: owner), from: owner.identity, with: resolver)
        #expect(relinked?.action?.cycle?.last?.target.action?.direction == .maximize)
    }

    @Test func linksFindTheSavedRadialMenuWhileTheBuiltInOneShows() {
        let builtIn = RadialMenuBinding(configID: "top-right-quarter", target: .action(WindowAction(.topRightQuarter)))
        let saved = RadialMenuBinding(configID: "top-right-quarter", target: .action(WindowAction(.leftHalf)))
        let resolver = BindingLinkResolver(keybinds: [], gestures: [], radialMenuActions: [builtIn], savedRadialMenuActions: [saved])

        #expect(resolver.resolvedAction(for: BindingLink(.radialMenu, id: "top-right-quarter"))?.direction == .leftHalf)
    }

    @Test func bindingsLinkingToACycleHaveStepsOfTheirOwn() {
        let cycle = Keybind(keys: [.kVK_ANSI_C], target: .action(WindowAction(cycle: [WindowAction(.leftHalf), WindowAction(.rightHalf)])))
        let first = RadialMenuBinding(target: .link(link(to: cycle)))
        let second = GestureBinding(kind: .swipeUp, action: .singleAction(.link(link(to: cycle))))
        let resolver = resolver(keybinds: [cycle], gestures: [second], radialMenuActions: [first])

        let actions = [cycle.resolvedAction(with: resolver), first.resolvedAction(with: resolver), second.resolvedAction(with: resolver)]
        let stepIDs = actions.map { Set($0?.cycleActions?.map(\.id) ?? []) }
        #expect(stepIDs.allSatisfy { $0.count == 2 })
        #expect(stepIDs[0].isDisjoint(with: stepIDs[1]) && stepIDs[1].isDisjoint(with: stepIDs[2]) && stepIDs[0].isDisjoint(with: stepIDs[2]))
    }

    @Test func linksToAStashShareStorageWithDistinctActionIDs() {
        let stash = Keybind(keys: [.kVK_ANSI_S], target: .action(WindowAction(.stash)))
        let linked = RadialMenuBinding(target: .link(link(to: stash)))
        let resolver = resolver(keybinds: [stash], radialMenuActions: [linked])

        let linkedAction = linked.resolvedAction(with: resolver)
        #expect(linkedAction?.id == linked.id)
        #expect(linkedAction?.stashID == stash.id)

        var cycle = WindowAction(cycle: [WindowAction(.center)])
        let step = CycleStep(target: .link(link(to: stash)))
        cycle.cycle?.append(step)
        let resolvedStep = resolver.resolvingCycle(of: cycle).cycleActions?.last
        #expect(resolvedStep?.id == step.id)
        #expect(resolvedStep?.stashID == stash.id)

        var coordinator = CycleActionCoordinator(keys: { _ in [] })
        cycle.cycle?.reverse()
        let selection = coordinator.proposeAction(
            for: 1,
            in: resolver.resolvingCycle(of: cycle),
            currentAction: WindowAction(.noSelection),
            currentParentAction: nil,
            recordedAction: stash.target.action,
            restartAtBeginningWhenInterrupted: false,
            mode: .advance(.forward)
        )
        #expect(selection?.action.id == step.id)
    }

    @Test func linksToACycleShareOnlyTheStashStorageID() throws {
        let cycle = Keybind(keys: [.kVK_ANSI_C], target: .action(WindowAction(cycle: [WindowAction(.stash), WindowAction(.leftHalf)])))
        let linked = RadialMenuBinding(target: .link(link(to: cycle)))
        let resolver = resolver(keybinds: [cycle], radialMenuActions: [linked])

        let own = try #require(cycle.resolvedAction(with: resolver)?.cycleActions)
        let linkedActions = try #require(linked.resolvedAction(with: resolver)?.cycleActions)
        let stash = try #require(own.first)
        #expect(linkedActions.map(\.direction) == [.stash, .leftHalf])
        #expect(Set(linkedActions.map(\.id)).isDisjoint(with: own.map(\.id)))
        #expect(linkedActions.first?.stashID == stash.id)
    }

    @Test func stashAliasesKeepTheirOwnKeysAndRadialSlots() throws {
        let stash = GestureBinding(kind: .swipeUp, action: .singleAction(.action(WindowAction(.stash))))
        let target = BindingTarget.link(link(to: stash))
        let first = Keybind(keys: [.kVK_ANSI_S], target: target)
        let second = Keybind(keys: [.kVK_ANSI_K], target: target)
        let slots = [RadialMenuBinding(target: target), RadialMenuBinding(target: target)]
        let resolver = resolver(keybinds: [first, second], gestures: [stash], radialMenuActions: slots)
        let snapshot = WindowActionCache.snapshot(linkResolver: resolver, triggerKey: [.kVK_Function], cycleBackwardsOnShiftPressed: false)

        let secondShortcut = try #require(snapshot.actionsByKeybind[second.keys])
        #expect(snapshot.keysByActionID[secondShortcut.id] == second.keys)
        let secondSlot = try #require(slots[1].resolvedAction(with: resolver))
        #expect(slots.first { $0.runs(secondSlot, with: resolver) }?.id == slots[1].id)
    }

    @Test func newConfigIDsSkipIDsOtherBindingsUse() {
        let saved = Keybind(configID: "maximize-2", keys: [.kVK_ANSI_M], target: .action(WindowAction(.maximize)))
        let removedLink = RadialMenuBinding(target: .link(BindingLink(.keybind, id: "maximize")))
        let resolver = resolver(keybinds: [saved, maximize], radialMenuActions: [removedLink])

        #expect(LoopAutomationIdentity.cliIDs(of: .keybind, in: resolver)[maximize.id] == "maximize-3")
    }

    @Test func removingABindingFindsLinksFromOutsideWhatsRemoved() {
        let toKeybind = RadialMenuBinding(target: .link(link(to: maximize)))
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle?.append(CycleStep(target: .link(link(to: maximize))))
        let fromCycle = GestureBinding(kind: .swipeDown, action: .singleAction(.action(cycle)))

        #expect(resolver(keybinds: [maximize], radialMenuActions: [toKeybind]).hasLinks(to: [maximize.identity]))
        #expect(resolver(keybinds: [maximize], gestures: [fromCycle]).hasLinks(to: [maximize.identity]))
        #expect(!resolver(keybinds: [maximize], radialMenuActions: [toKeybind]).hasLinks(to: [maximize.identity, toKeybind.identity]))
        #expect(!resolver(keybinds: [maximize], radialMenuActions: [slot]).hasLinks(to: [maximize.identity]))
    }

    @Test func linksToARemovedBindingAreUnlinkedOrRemoved() {
        let toKeybind = BindingTarget.link(link(to: maximize))
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle?.append(CycleStep(target: .link(link(to: maximize))))
        let resolver = resolver(keybinds: [maximize])
        let removed: Set = [maximize.identity]

        let unlinked = toKeybind.removingLinks(to: removed, .unlink, with: resolver)
        #expect(unlinked?.action?.direction == .maximize)
        #expect(unlinked?.action?.id != maximize.id)
        #expect(toKeybind.removingLinks(to: removed, .remove, with: resolver) == nil)

        let unlinkedCycle = BindingTarget.action(cycle).removingLinks(to: removed, .unlink, with: resolver)
        #expect(unlinkedCycle?.action?.cycle?.map(\.target.link) == [nil, nil])
        #expect(unlinkedCycle?.action?.cycle?.last?.target.action?.direction == .maximize)
        #expect(unlinkedCycle?.action?.cycle?.last?.id == cycle.cycle?.last?.id)

        let trimmedCycle = BindingTarget.action(cycle).removingLinks(to: removed, .remove, with: resolver)
        #expect(trimmedCycle?.action?.cycleActions?.map(\.direction) == [.center])

        let cycleKeybind = Keybind(keys: [.kVK_ANSI_C], target: .action(cycle))
        let toCycle = BindingTarget.link(link(to: cycleKeybind))
        let both = self.resolver(keybinds: [maximize, cycleKeybind])
        let unlinkedBoth = toCycle.removingLinks(to: [maximize.identity, cycleKeybind.identity], .unlink, with: both)
        #expect(unlinkedBoth?.action?.cycle?.map(\.target.link) == [nil, nil])
        #expect(unlinkedBoth?.action?.cycle?.last?.target.action?.direction == .maximize)
    }

    @Test func cycleStepsKeepWhatTheyRanWhenTheirLinkCantBeLinkedFromACycle() {
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle?.append(CycleStep(target: .link(link(to: maximize))))
        let detached = BindingTarget.action(cycle).detachingCycleSteps(linkingTo: maximize.identity, with: resolver(keybinds: [maximize]))

        #expect(detached?.action?.cycle?.map(\.target.link) == [nil, nil])
        #expect(detached?.action?.cycle?.last?.target.action?.direction == .maximize)
        #expect(BindingTarget.action(WindowAction(.center)).detachingCycleSteps(linkingTo: maximize.identity, with: resolver(keybinds: [maximize])) == nil)
    }

    @Test func idsLinksReferToIncludeLinksThatLeadNowhereAndCycleSteps() {
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle?.append(CycleStep(target: .link(BindingLink(.keybind, id: "in-cycle"))))
        let resolver = resolver(
            keybinds: [Keybind(target: .action(cycle))],
            radialMenuActions: [RadialMenuBinding(target: .link(BindingLink(.keybind, id: "removed"))), RadialMenuBinding(target: .link(BindingLink(.gesture, id: "other")))]
        )

        #expect(resolver.linkedIDs(of: .keybind) == ["in-cycle", "removed"])
    }

    @Test func removedBindingsAndRadialMenuGesturesResolveToNothing() {
        let resolver = resolver(gestures: [radialGesture])

        #expect(resolver.resolvedAction(for: BindingLink(.keybind, id: UUID().uuidString)) == nil)
        #expect(resolver.resolvedAction(for: link(to: radialGesture)) == nil)
        #expect(!resolver.canBeLinked(radialGesture.identity))
    }

    @Test func slotsRunWhatTheBindingTheyLinkToRan() {
        let linkedSlot = RadialMenuBinding(target: .link(link(to: maximize)))
        var edited = maximize
        edited.target = .action(WindowAction(.center))
        let resolver = resolver(keybinds: [edited], radialMenuActions: [linkedSlot, slot])
        let fromKeybind = edited.resolvedAction(with: resolver)
        let fromSlot = linkedSlot.resolvedAction(with: resolver)

        #expect(fromKeybind?.id == maximize.id)
        #expect(fromSlot?.id == linkedSlot.id)
        #expect(fromSlot?.direction == .center)
        #expect(fromKeybind.map { linkedSlot.runs($0, with: resolver) } == true)
        #expect(fromSlot.map { linkedSlot.runs($0, with: resolver) } == true)
        #expect(fromKeybind.map { slot.runs($0, with: resolver) } == false)
    }

    @Test func keybindsLinkingNowhereRunNothingUnderTheirOwnID() {
        let broken = keybind(linkingTo: BindingLink(.gesture, id: UUID().uuidString))
        let snapshot = WindowActionCache.snapshot(linkResolver: resolver(keybinds: [broken]), triggerKey: [.kVK_Function], cycleBackwardsOnShiftPressed: false)

        #expect(snapshot.actionsByKeybind[broken.keys]?.direction == .noAction)
        #expect(snapshot.actionsByKeybind[broken.keys]?.id == broken.id)
    }

    // MARK: - Cycles

    @Test func cycleStepsRunTheActionTheyLinkToUnderTheirOwnID() {
        let step = CycleStep(target: .link(link(to: swipe)))
        var cycle = WindowAction("Mixed", cycle: [WindowAction(.leftHalf)])
        cycle.cycle?.append(step)
        let resolved = resolver(gestures: [swipe]).resolvingCycle(of: cycle)

        #expect(resolved.cycleActions?.map(\.direction) == [.leftHalf, .topHalf])
        #expect(resolved.cycleActions?.last?.id == step.id)
        #expect(Keybind(target: .action(cycle)).target.editableAction(with: resolver(gestures: [swipe]))?.cycle?.last?.target.link != nil)
    }

    @Test func cycleStepsThatLeadNowhereOrToACycleAreLeftOut() {
        let halves = Keybind(target: .action(WindowAction("Halves", cycle: [WindowAction(.leftHalf)])))
        var cycle = WindowAction(cycle: [WindowAction(.center)])
        cycle.cycle? += [
            CycleStep(target: .link(link(to: halves))),
            CycleStep(target: .link(BindingLink(.gesture, id: "removed")))
        ]
        let resolver = resolver(keybinds: [halves, maximize])

        #expect(resolver.resolvingCycle(of: cycle).cycleActions?.map(\.direction) == [.center])
        #expect(!resolver.canBeLinked(fromCycle: halves.identity))
        #expect(resolver.canBeLinked(fromCycle: maximize.identity))
    }

    @Test func linkedKeybindsKeepTheirOwnKeysForCycling() {
        let cycle = Keybind(keys: [.kVK_Shift, .kVK_UpArrow], target: .action(WindowAction(.init(localized: "Top Cycle"), cycle: [.init(.topHalf), .init(.topThird)])))
        let linked = keybind(linkingTo: link(to: cycle), keys: [.kVK_ANSI_X])

        for keybinds in [[cycle, linked], [linked, cycle]] {
            let snapshot = WindowActionCache.snapshot(
                linkResolver: resolver(keybinds: keybinds),
                triggerKey: [.kVK_Function],
                cycleBackwardsOnShiftPressed: true
            )
            let linkedAction = snapshot.actionsByKeybind[[.kVK_ANSI_X]]
            let cycleAction = snapshot.actionsByKeybind[[.kVK_Shift, .kVK_UpArrow]]

            #expect(linkedAction?.direction == .cycle)
            #expect(linkedAction.flatMap { snapshot.keysByActionID[$0.id] } == [.kVK_ANSI_X])
            #expect(cycleAction.flatMap { snapshot.keysByActionID[$0.id] } == [.kVK_Shift, .kVK_UpArrow])
        }
    }

    // MARK: - Settings

    @Test func savedSettingsFromBeforeKeybindsWereSeparateStillRead() throws {
        let keybindID = UUID()
        let radial = #"{ "id" : "\#(UUID().uuidString)", "type" : { "keybindReference" : { "_0" : "\#(keybindID.uuidString)" } } }"#
        let decodedRadial = try JSONDecoder().decode(RadialMenuBinding.self, from: Data(radial.utf8))
        #expect(decodedRadial.target.link == BindingLink(.keybind, id: keybindID.uuidString))

        let keybind = #"{ "id" : "\#(keybindID.uuidString)", "direction" : "Maximize", "keybind" : [36], "bypassTriggerKey" : true }"#
        let decodedKeybind = try JSONDecoder().decode(Keybind.self, from: Data(keybind.utf8))
        #expect(decodedKeybind.id == keybindID)
        #expect(decodedKeybind.keys == [36])
        #expect(decodedKeybind.bypassTriggerKey == true)
        #expect(decodedKeybind.target.action?.direction == .maximize)
        #expect(decodedKeybind.configID == nil)
    }

    @Test func bindingsRoundTripThroughSettings() throws {
        let gestureLink = RadialMenuBinding(target: .link(BindingLink(.gesture, id: "swipe-up")))
        let decodedRadial = try JSONDecoder().decode(RadialMenuBinding.self, from: JSONEncoder().encode(gestureLink))
        #expect(decodedRadial.target.link == BindingLink(.gesture, id: "swipe-up"))

        var linked = keybind(linkingTo: BindingLink(.radialMenu, id: "bottom-half"))
        linked.configID = "my-link"
        linked.bypassTriggerKey = true
        #expect(try JSONDecoder().decode(Keybind.self, from: JSONEncoder().encode(linked)) == linked)
        #expect(try JSONDecoder().decode(Keybind.self, from: JSONEncoder().encode(maximize)) == maximize)
    }

    @Test func olderVersionsReadNewLinksAsDoingNothing() throws {
        let encoded = try JSONEncoder().encode(RadialMenuBinding(target: .link(BindingLink(.gesture, id: "swipe-up"))))
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let type = try #require(object["type"] as? [String: Any])
        let custom = try #require((type["custom"] as? [String: Any])?["_0"] as? [String: Any])

        #expect(Set(type.keys) == ["custom"])
        #expect(custom["direction"] as? String == WindowDirection.noAction.rawValue)
        // Older versions require `keybind` on every action
        #expect(custom["keybind"] as? [Any] != nil)

        let keybind = try JSONEncoder().encode(keybind(linkingTo: BindingLink(.gesture, id: "swipe-up")))
        let keybindObject = try #require(JSONSerialization.jsonObject(with: keybind) as? [String: Any])
        #expect(keybindObject["direction"] as? String == WindowDirection.noAction.rawValue)
        #expect(keybindObject["keybind"] as? [Any] != nil)

        var cycleAction = WindowAction(cycle: [])
        cycleAction.cycle = [CycleStep(target: .link(BindingLink(.gesture, id: "swipe-up")))]
        let cycle = Keybind(keys: [.kVK_ANSI_C], target: .action(cycleAction))
        let encodedCycle = try JSONEncoder().encode(cycle)
        #expect(try JSONDecoder().decode(Keybind.self, from: encodedCycle) == cycle)

        let cycleObject = try #require(JSONSerialization.jsonObject(with: encodedCycle) as? [String: Any])
        let step = try #require((cycleObject["cycle"] as? [[String: Any]])?.first)
        #expect(step["direction"] as? String == WindowDirection.noAction.rawValue)
        #expect(step["keybind"] as? [Any] != nil)
        #expect(step["link"] as? String == "gesture:swipe-up")
    }
}
