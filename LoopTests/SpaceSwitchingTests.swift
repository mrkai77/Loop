//
//  SpaceSwitchingTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

import Foundation
@testable import Loop
import Testing

struct SpaceSwitchingTests {
    private let spaces = [
        SkyLightToolBelt.ManagedSpace(id: 1, managedID: 1, type: 0, uuid: nil),
        SkyLightToolBelt.ManagedSpace(id: 2, managedID: 2, type: 4, uuid: nil),
        SkyLightToolBelt.ManagedSpace(id: 3, managedID: 3, type: 0, uuid: nil),
        SkyLightToolBelt.ManagedSpace(id: 4, managedID: 4, type: 0, uuid: nil)
    ]

    @Test func desktopIndexIncludesFullscreenHops() {
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 0, destination: .desktop(2)) == 2)
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 0, destination: .nextSpace) == 2)
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 2, destination: .previousSpace) == 0)
    }

    @Test func desktopBounds() {
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 0, destination: .previousSpace) == 0)
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 3, destination: .nextSpace) == 3)
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 0, destination: .desktop(16)) == 3)
        #expect(SpaceSwitcher.targetIndex(in: spaces, current: 0, destination: .desktop(0)) == nil)
    }

    @Test func onlyActionsThatActOnAWindowNeedOne() {
        #expect(!WindowDirection.switchToSpace2.needsWindow)
        #expect(!WindowDirection.switchToNextSpace.needsWindow)
        #expect(!WindowDirection.noSelection.needsWindow)
        #expect(WindowDirection.noAction.needsWindow)
        #expect(!WindowDirection.focusLeft.needsWindow)
        #expect(!WindowDirection.nextScreen.needsWindow)
        #expect(WindowDirection.moveToSpace2.needsWindow)
        #expect(WindowDirection.leftHalf.needsWindow)
    }

    @Test func symbolicHotKeys() {
        typealias HotKey = SkyLightToolBelt.SymbolicHotKey
        #expect(HotKey(desktopNumber: 1) == .switchToDesktop1)
        #expect(HotKey(desktopNumber: 1)?.rawValue == 118)
        #expect(HotKey(desktopNumber: 16)?.rawValue == 133)
        #expect(HotKey(desktopNumber: 0) == nil)
        #expect(HotKey(desktopNumber: 17) == nil)
        #expect(HotKey.moveLeftASpace.rawValue == 79)
        #expect(HotKey.moveRightASpace.rawValue == 81)
    }

    @Test func predictedHopsReconcileInOrder() {
        let prediction = SpaceSwitcher.Prediction(observed: 1, hops: [2, 3], time: 10)
        #expect(prediction.reconciled(live: 1, now: 10.1) == prediction)
        #expect(prediction.reconciled(live: 2, now: 10.2)?.hops == [3])
        #expect(prediction.reconciled(live: 3, now: 10.3) == nil)
        #expect(prediction.reconciled(live: 4, now: 10.3) == nil)
        #expect(SpaceSwitcher.Prediction(observed: 1, hops: [2], time: 10).reconciled(live: 3, now: 10.1) == nil)
        #expect(prediction.reconciled(live: 1, now: 11) == nil)
        #expect(prediction.reconciled(live: 2, now: 10.2)?.reconciled(live: 1, now: 10.3) == nil)
    }

    @Test func boundedStepsAccountForLiveAndPendingSpaces() {
        #expect(SpaceSwitcher.boundedSteps(from: 1, to: 2, possibleIndices: [2, 1], count: 3) == 0)
        #expect(SpaceSwitcher.boundedSteps(from: 1, to: 0, possibleIndices: [0, 1], count: 3) == 0)
        #expect(SpaceSwitcher.boundedSteps(from: 1, to: 3, possibleIndices: [0, 1], count: 4) == 2)
    }

    private var threeDesktops: [SkyLightToolBelt.ManagedSpace] {
        (1...3).map { SkyLightToolBelt.ManagedSpace(id: UInt64($0), managedID: UInt64($0), type: 0, uuid: nil) }
    }

    @Test func clampThenPreviousAndFirstDesktop() throws {
        let desktops = threeDesktops
        var state = SpaceSwitcher.PredictionState()
        state.recordHop(to: 3, live: 2, now: 0)
        state.reconcile(live: 3, now: 0.1)
        let current = try #require(state.currentIndex(in: desktops, live: 3))
        let target = try #require(SpaceSwitcher.targetIndex(in: desktops, current: current, destination: .nextSpace))
        #expect(state.nextStep(in: desktops, live: 3, target: target, now: 0.1) == .complete)
        #expect(state.prediction == nil)

        state.reconcile(live: 3, now: 0.9)
        #expect(state.nextStep(in: desktops, live: 3, target: 1, now: 0.9) == .swipe(to: 1))
        state.recordHop(to: 2, live: 3, now: 0.9)
        state.reconcile(live: 2, now: 1.1)
        #expect(state.nextStep(in: desktops, live: 2, target: 0, now: 1.1) == .swipe(to: 0))
        state.recordHop(to: 1, live: 2, now: 1.1)
        state.reconcile(live: 1, now: 1.2)
        #expect(state.prediction == nil)
    }

    @Test func fourRapidNextPressesNeverOvershoot() throws {
        let desktops = threeDesktops
        var state = SpaceSwitcher.PredictionState()
        var posted: [Int] = []
        for press in 0 ..< 4 {
            let now = Double(press) * 0.05
            state.reconcile(live: 1, now: now)
            let current = try #require(state.currentIndex(in: desktops, live: 1))
            let target = try #require(SpaceSwitcher.targetIndex(in: desktops, current: current, destination: .nextSpace))
            if case let .swipe(index) = state.nextStep(in: desktops, live: 1, target: target, now: now) {
                posted.append(index)
                state.recordHop(to: desktops[index].id, live: 1, now: now)
            }
        }
        #expect(posted == [1, 2])
        #expect(state.prediction?.time == 0.05)
        state.reconcile(live: 3, now: 0.2)
        #expect(state.prediction == nil)
    }

    @Test func immediateReverseWaitsForPendingHopThenPosts() {
        let desktops = threeDesktops
        var state = SpaceSwitcher.PredictionState()
        state.recordHop(to: 2, live: 1, now: 0)
        state.reconcile(live: 1, now: 0.05)
        #expect(state.nextStep(in: desktops, live: 1, target: 0, now: 0.05) == .wait)
        state.reconcile(live: 2, now: 0.15)
        #expect(state.nextStep(in: desktops, live: 2, target: 0, now: 0.15) == .swipe(to: 0))
        state.recordHop(to: 1, live: 2, now: 0.15)
        state.reconcile(live: 1, now: 0.3)
        #expect(state.prediction == nil)
    }

    @Test func missingAndUnexpectedHopsUseLiveState() {
        let desktops = threeDesktops
        var state = SpaceSwitcher.PredictionState()
        state.recordHop(to: 2, live: 1, now: 0)
        state.reconcile(live: 3, now: 0.1)
        #expect(state.prediction == nil)
        #expect(state.nextStep(in: desktops, live: 3, target: 2, now: 0.1) == .complete)
        #expect(state.nextStep(in: desktops, live: 3, target: 1, now: 0.1) == .wait)
        #expect(!state.isSettled(now: 0.1))
        state.reconcile(live: 3, now: 1.2)
        #expect(state.prediction == nil)
        #expect(state.isSettled(now: 1.2))
        #expect(state.nextStep(in: desktops, live: 3, target: 0, now: 1.2) == .swipe(to: 1))
    }

    @Test func unexpectedTransitionBlocksInstantSwipesUntilQueuedGesturesExpire() {
        let desktops = (1...4).map { SkyLightToolBelt.ManagedSpace(id: UInt64($0), managedID: UInt64($0), type: 0, uuid: nil) }
        // Verify both directions, with a late queued hop landing at the boundary.
        for (origin, expected, unexpected, boundary) in [(1, 2, 3, 4), (4, 3, 2, 1)] {
            var state = SpaceSwitcher.PredictionState()
            state.recordHop(to: UInt64(expected), live: UInt64(origin), now: 0)
            state.reconcile(live: UInt64(unexpected), now: 0.1)
            #expect(state.prediction == nil)
            #expect(state.nextStep(in: desktops, live: UInt64(unexpected), target: boundary - 1, now: 0.1) == .wait)
            #expect(state.nextStep(in: desktops, live: UInt64(unexpected), target: boundary - 1, now: 0.99) == .wait)
            state.reconcile(live: UInt64(boundary), now: 0.5)
            #expect(state.isSettled(now: 1))
            #expect(state.nextStep(in: desktops, live: UInt64(boundary), target: boundary - 1, now: 1) == .complete)
        }
    }

    @Test func numberedShortcutRequiresAnUnambiguousUsableBinding() {
        #expect(DockWindowMover.numberedShortcut(desktopNumber: 2, displayCount: 1, isMenuBarDisplay: true, usable: true) == .switchToDesktop2)
        #expect(DockWindowMover.numberedShortcut(desktopNumber: 2, displayCount: 1, isMenuBarDisplay: true, usable: false) == nil)
        #expect(DockWindowMover.numberedShortcut(desktopNumber: 2, displayCount: 2, isMenuBarDisplay: true, usable: true) == nil)
        #expect(DockWindowMover.numberedShortcut(desktopNumber: 2, displayCount: 2, isMenuBarDisplay: false, usable: true) == nil)
        #expect(DockWindowMover.numberedShortcut(desktopNumber: 17, displayCount: 1, isMenuBarDisplay: true, usable: true) == nil)
    }

    @Test func bridgedVersionGate() {
        #expect(DockWindowMover.bridgedMoveAvailable(version: .init(majorVersion: 27, minorVersion: 2, patchVersion: 9)))
        #expect(!DockWindowMover.bridgedMoveAvailable(version: .init(majorVersion: 27, minorVersion: 3, patchVersion: 0)))
        #expect(!DockWindowMover.bridgedMoveAvailable(version: .init(majorVersion: 28, minorVersion: 0, patchVersion: 0)))
    }
}
