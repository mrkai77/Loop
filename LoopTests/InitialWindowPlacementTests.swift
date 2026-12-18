//
//  InitialWindowPlacementTests.swift
//  LoopTests
//

@testable import Loop
import SwiftUI
import Testing

struct InitialWindowPlacementTests {
    @Test func unassignedAppStaysInactiveUntilAnActionIsPicked() {
        var action = WindowAction(.noAction)
        #expect(!InitialWindowFrames.supports(action))

        action.pick(.leftHalf)
        #expect(InitialWindowFrames.supports(action))
    }

    @Test func placementSupportsOnlyFixedFrames() {
        let expected = Set(
            [.maximize, .almostMaximize, .custom] + WindowDirection.halves + WindowDirection.quarters
                + WindowDirection.horizontalThirds + WindowDirection.verticalThirds + WindowDirection.horizontalFourths
        )
        #expect(Set(WindowDirection.allCases.filter(InitialWindowFrames.supports)) == expected)
        #expect(InitialWindowFrames.supports(WindowAction(.custom, sizeMode: .custom)))
        #expect(!InitialWindowFrames.supports(WindowAction(.custom, sizeMode: .initialSize)))
        #expect(!InitialWindowFrames.supports(WindowAction(.custom, sizeMode: .preserveSize)))
        #expect(!InitialWindowFrames.supports(WindowAction(.custom)))
    }

    @Test func builtInActionsUseTheSameDisplayBounds() {
        let bounds = CGRect(x: -1000, y: 25, width: 1000, height: 800)
        let half = ResizeContext(bounds: bounds, padding: .zero, action: WindowAction(.leftHalf))
        let maximize = ResizeContext(bounds: bounds, padding: .zero, action: WindowAction(.maximize))
        #expect(InitialWindowFrames.placementFrame(in: half) == CGRect(x: -1000, y: 25, width: 500, height: 800))
        #expect(InitialWindowFrames.placementFrame(in: maximize) == bounds)
    }

    @Test func runningAppCombinesItsOwnCoreGraphicsAndAccessibilityWindows() {
        let windows: [[String: Any]] = [
            [kCGWindowOwnerPID as String: NSNumber(value: 42), kCGWindowNumber as String: NSNumber(value: 1)],
            [kCGWindowOwnerPID as String: NSNumber(value: 42), kCGWindowNumber as String: NSNumber(value: 2)],
            [kCGWindowOwnerPID as String: NSNumber(value: 99), kCGWindowNumber as String: NSNumber(value: 3)]
        ]
        let ids = InitialWindowFrames.windowIDsByPID(in: windows)
        #expect(ids[42] == [1, 2])
        var tracker = InitialWindowFrames.WindowTracker(start: .running(existing: ids[42] ?? []), listed: [3])
        // IDs 1 and 2 were offscreen or behind another tab when observation began.
        #expect(tracker.claim(1) == false)
        #expect(tracker.claim(2) == false)
        #expect(tracker.claim(3) == false)
        #expect(tracker.claim(4) == true)
        #expect(tracker.claim(4) == false)
        #expect(tracker.readiness(for: 4, isListed: true, hasMultipleTabs: true) == .skip)
    }

    @Test func backgroundTabCannotBeReclaimedAfterTimingOut() {
        var tracker = InitialWindowFrames.WindowTracker(start: .launch, listed: [])
        #expect(tracker.claim(2) == true)
        tracker.captureLaunchWindows([1])
        #expect(tracker.readiness(for: 2, isListed: false, hasMultipleTabs: false) == .wait)
        #expect(tracker.readiness(for: 1, isListed: true, hasMultipleTabs: true) == .ready)
        // Closing the other tab can make AX report the same ID as a standalone window.
        #expect(tracker.claim(2) == false)
    }

    @Test(arguments: [true, false])
    func launchSnapshotCanContainSeveralRestoredGroups(delayed: Bool) {
        var tracker = InitialWindowFrames.WindowTracker(start: .launch, listed: delayed ? [] : [1, 2])
        tracker.captureLaunchWindows([1, 2])
        #expect(tracker.readiness(for: 1, isListed: true, hasMultipleTabs: true) == .ready)
        #expect(tracker.readiness(for: 2, isListed: true, hasMultipleTabs: true) == .ready)
        tracker.captureLaunchWindows([3])
        #expect(tracker.readiness(for: 3, isListed: true, hasMultipleTabs: true) == .skip)
        #expect(tracker.readiness(for: 4, isListed: true, hasMultipleTabs: false) == .ready)
    }

    @Test func skippedLaunchWindowDoesNotLetALaterTabMoveTheGroup() {
        var tracker = InitialWindowFrames.WindowTracker(start: .launch, listed: [])
        #expect(tracker.claim(1) == true)
        tracker.captureLaunchWindows([1])
        // A minimized window skips the resize checks entirely.
        tracker.captureLaunchWindows([2])
        #expect(tracker.readiness(for: 2, isListed: true, hasMultipleTabs: true) == .skip)
        #expect(tracker.claim(1) == false)
    }

    @Test func emptyLaunchListCannotAuthorizeATabAfterTimeout() {
        var tracker = InitialWindowFrames.WindowTracker(start: .launch, listed: [])
        tracker.captureLaunchWindows([])
        tracker.finishLaunchIfUnresolved()
        tracker.captureLaunchWindows([2])
        #expect(tracker.readiness(for: 2, isListed: true, hasMultipleTabs: true) == .skip)
    }

    @Test func coordinatePlacementMatchesCustomActionAtTheRightEdge() {
        let bounds = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let action = WindowAction(
            .custom,
            unit: .percentage,
            width: 50,
            height: 50,
            xPoint: 80,
            yPoint: 0,
            positionMode: .coordinates,
            sizeMode: .custom
        )
        let context = ResizeContext(bounds: bounds, padding: .zero, action: action)
        let customFrame = context.getTargetFrame().padded
        #expect(customFrame == CGRect(x: -200, y: 0, width: 200, height: 400))
        #expect(InitialWindowFrames.placementFrame(in: context) == customFrame)
    }

    @Test(arguments: [CGSize(width: 0, height: 50), CGSize(width: 50, height: 0), .zero])
    func explicitZeroDimensionsReachTheWindowSetter(_ size: CGSize) {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let action = WindowAction(
            .custom,
            unit: .percentage,
            width: size.width,
            height: size.height,
            positionMode: .coordinates,
            sizeMode: .custom
        )
        let context = ResizeContext(bounds: bounds, padding: .zero, action: action)
        let target = InitialWindowFrames.placementFrame(in: context)
        #expect(target?.size == CGSize(width: size.width * 10, height: size.height * 8))
    }

    @Test func frameStaysReachableOnASecondaryDisplay() {
        let bounds = CGRect(x: -1600, y: 25, width: 1600, height: 1000)
        let oversized = CGRect(x: -1800, y: -100, width: 2000, height: 1200)
        #expect(InitialWindowFrames.constrain(oversized, to: bounds) == bounds)
        #expect(InitialWindowFrames.constrain(CGRect(x: 100, y: 900, width: 800, height: 600), to: bounds)
            == CGRect(x: -800, y: 425, width: 800, height: 600))
        #expect(InitialWindowFrames.constrain(CGRect(x: 0, y: 0, width: -800, height: 600), to: bounds) == nil)
    }

    @Test @MainActor func retriesAnInitiallyNonresizableWindow() async {
        var attempts = 0
        let ready = await InitialWindowFrames.waitUntilReady {
            attempts += 1
            return attempts == 1 ? .wait : .ready
        }
        #expect(ready)
        #expect(attempts == 2)
    }

    @Test @MainActor func skipStopsImmediatelyAndWaitingIsBounded() async {
        var skipped = 0
        let shouldSkip = await InitialWindowFrames.waitUntilReady {
            skipped += 1
            return .skip
        }
        var waited = 0
        let neverReady = await InitialWindowFrames.waitUntilReady {
            waited += 1
            return .wait
        }
        #expect(!shouldSkip && skipped == 1)
        #expect(!neverReady && waited == 4)
    }

    @Test @MainActor func cancellationStopsPendingPlacement() async {
        var attempts = 0
        var task: Task<Bool, Never>?
        await withCheckedContinuation { continuation in
            task = Task {
                await InitialWindowFrames.waitUntilReady {
                    attempts += 1
                    if attempts == 1 {
                        continuation.resume()
                    }
                    return attempts == 1 ? .wait : .ready
                }
            }
        }
        task?.cancel()
        let ready = await task?.value
        #expect(ready == false)
        #expect(attempts == 1)
    }
}
