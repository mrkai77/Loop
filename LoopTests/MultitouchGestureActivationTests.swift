//
//  MultitouchGestureActivationTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-09-18.
//

import CoreGraphics
@testable import Loop
import Testing

@MainActor
struct MultitouchGestureActivationTests {
    @Test func effectiveActivationZoneForcesTwoFingerGesturesToTitlebar() {
        let twoFingerAnywhere = gesture(
            fingerCount: 2,
            kind: .swipeUp,
            activationZone: .anywhere
        )
        let threeFingerAnywhere = gesture(
            fingerCount: 3,
            kind: .swipeUp,
            activationZone: .anywhere
        )

        #expect(twoFingerAnywhere.effectiveActivationZone == .titlebar)
        #expect(threeFingerAnywhere.effectiveActivationZone == .anywhere)
    }

    @Test func outsideTitlebarContextRejectsTitlebarSwitches() {
        let session = MultitouchGestureSession()
        let maximize = gesture(kind: .swipeUp, activationZone: .anywhere)
        let leftHalf = gesture(kind: .swipeLeft, activationZone: .titlebar)
        let magnify = gesture(kind: .magnifyOut, activationZone: .titlebar)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: false
        )

        #expect(session.begin(
            activationContext: context,
            gesture: maximize,
            loopWasAlreadyOpen: true
        ))
        #expect(!session.switchSwipeGesture(to: leftHalf, distance: 1))
        #expect(!session.switchMagnifyGesture(to: magnify, distance: 1))
        #expect(session.resolvedGesture?.id == maximize.id)
    }

    @Test func titlebarContextAllowsTitlebarSwitches() {
        let session = MultitouchGestureSession()
        let maximize = gesture(kind: .swipeUp, activationZone: .anywhere)
        let leftHalf = gesture(kind: .swipeLeft, activationZone: .titlebar)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: true
        )

        #expect(session.begin(
            activationContext: context,
            gesture: maximize,
            loopWasAlreadyOpen: true
        ))
        #expect(session.switchSwipeGesture(to: leftHalf, distance: 1))
        #expect(session.resolvedGesture?.id == leftHalf.id)
    }

    @Test func onlyActionsThatDontNeedAWindowBeginWithoutOne() {
        let swipeLeft = gesture(kind: .swipeLeft, activationZone: .anywhere)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: false
        )

        let withWindowAction = MultitouchGestureSession()
        #expect(!withWindowAction.begin(
            activationContext: context,
            gesture: swipeLeft,
            loopWasAlreadyOpen: false
        ))

        let windowlessAction = MultitouchGestureSession()
        #expect(windowlessAction.begin(
            activationContext: context,
            gesture: swipeLeft,
            loopWasAlreadyOpen: false,
            needsWindow: false
        ))
        guard case .noWindow? = windowlessAction.pendingTarget else {
            Issue.record("Expected Loop to open without a window")
            return
        }
    }

    @Test func gesturesNeverStartOverExcludedApps() {
        let session = MultitouchGestureSession()
        let swipeLeft = gesture(kind: .swipeLeft, activationZone: .anywhere)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: true,
            startedOverExcludedApp: true
        )

        #expect(!session.begin(
            activationContext: context,
            gesture: swipeLeft,
            loopWasAlreadyOpen: true,
            needsWindow: false
        ))
        #expect(session.isGestureRejected)
        #expect(!session.shouldAttemptBegin(with: swipeLeft))
    }

    @Test func openLoopDoesNotBypassInitialTitlebarRequirement() {
        let session = MultitouchGestureSession()
        let leftHalf = gesture(kind: .swipeLeft, activationZone: .titlebar)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: false
        )

        #expect(!session.begin(
            activationContext: context,
            gesture: leftHalf,
            loopWasAlreadyOpen: true
        ))
        #expect(session.isGestureRejected)
        #expect(!session.hasGestureBegun)
    }

    @Test func rejectedDirectionalCandidateCanRetryWithAnywhereAction() {
        let session = MultitouchGestureSession()
        let titlebarOnly = gesture(kind: .swipeLeft, activationZone: .titlebar)
        let anywhere = gesture(kind: .swipeRight, activationZone: .anywhere)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: false
        )

        #expect(!session.begin(
            activationContext: context,
            gesture: titlebarOnly,
            loopWasAlreadyOpen: true
        ))
        #expect(session.isGestureRejected)
        #expect(!session.shouldAttemptBegin(with: titlebarOnly))
        #expect(session.shouldAttemptBegin(with: anywhere))

        #expect(session.begin(
            activationContext: context,
            gesture: anywhere,
            loopWasAlreadyOpen: true
        ))
        #expect(!session.isGestureRejected)
        #expect(session.resolvedGesture?.id == anywhere.id)
    }

    @Test func rejectedStrokeStaysLockedUntilItEnds() {
        let session = MultitouchGestureSession()
        let right = gesture(kind: .swipeRight, activationZone: .anywhere)
        let up = gesture(kind: .swipeUp, activationZone: .anywhere)
        let context = MultitouchGestureActivationContext(
            targetWindow: nil,
            startedInTitlebar: false
        )

        // No target window and Loop isn't open, so the stroke is rejected
        #expect(!session.begin(
            activationContext: context,
            gesture: right,
            loopWasAlreadyOpen: false
        ))
        #expect(!session.shouldAttemptBegin(with: up))

        session.reset(endsStroke: false)
        #expect(!session.shouldAttemptBegin(with: up))

        session.reset()
        #expect(session.begin(
            activationContext: context,
            gesture: up,
            loopWasAlreadyOpen: true
        ))

        session.abandonStroke()
        #expect(!session.shouldAttemptBegin(with: right))
    }

    @Test func returningToACommittedActionIsARevisit() {
        let session = MultitouchGestureSession()
        let right = gesture(kind: .swipeRight, activationZone: .anywhere)
        let left = gesture(kind: .swipeLeft, activationZone: .anywhere)
        var revisits: [Bool] = []

        #expect(session.begin(
            activationContext: .init(targetWindow: nil, startedInTitlebar: false),
            gesture: right,
            loopWasAlreadyOpen: true
        ))
        session.setSwipeActivationDistance(0.08)

        session.commitSwipe(distance: 0.1, newKey: .gesture(right.id), step: 0.15) { _ in
            revisits.append(session.isRevisitingAction)
        }
        #expect(session.switchSwipeGesture(to: left, distance: 0.1))
        revisits.append(session.isRevisitingAction)
        #expect(session.switchSwipeGesture(to: right, distance: 0.1))
        revisits.append(session.isRevisitingAction)

        // Back through the move-back zone, then out to the same action again
        #expect(session.resetSwipeActionIfNeeded(distance: 0.05))
        #expect(!session.shouldSuppressSwipeAction(distance: 0.2))
        session.commitSwipe(distance: 0.2, newKey: .gesture(right.id), step: 0.15) { _ in
            revisits.append(session.isRevisitingAction)
        }

        // Crossing steps advances the cycle as usual
        session.commitSwipe(distance: 0.4, newKey: .gesture(right.id), step: 0.15) { _ in
            revisits.append(session.isRevisitingAction)
        }

        #expect(revisits == [false, false, true, true, false, false])
    }

    @Test func activationContextIsOwnedAndResetPerSession() {
        let insideSession = MultitouchGestureSession()
        let outsideSession = MultitouchGestureSession()
        let anywhere = gesture(kind: .swipeUp, activationZone: .anywhere)
        let titlebar = gesture(kind: .swipeLeft, activationZone: .titlebar)

        #expect(insideSession.begin(
            activationContext: .init(targetWindow: nil, startedInTitlebar: true),
            gesture: anywhere,
            loopWasAlreadyOpen: true
        ))
        #expect(outsideSession.begin(
            activationContext: .init(targetWindow: nil, startedInTitlebar: false),
            gesture: anywhere,
            loopWasAlreadyOpen: true
        ))

        #expect(insideSession.canActivate(titlebar))
        #expect(!outsideSession.canActivate(titlebar))

        insideSession.reset()
        #expect(!insideSession.canActivate(anywhere))
        #expect(outsideSession.canActivate(anywhere))
    }

    @Test func fixedFrameActionsAreNotRapidRepeat() {
        #expect(!WindowAction(.leftHalf).allowsRapidRepeat)
        #expect(!WindowAction(.maximize).allowsRapidRepeat)
        #expect(WindowAction(.larger).allowsRapidRepeat)
    }

    @Test func swipeMoveBackZoneResetsAndSuppressesActionUntilLeavingZone() {
        let session = MultitouchGestureSession()
        var fireCount = 0
        let action = MultitouchGestureSession.ActionKey.radialSlot(0)
        session.setSwipeActivationDistance(0.08)

        session.commitSwipe(distance: 0.23, newKey: action, step: 0.15) { _ in
            fireCount += 1
        }
        #expect(fireCount == 1)
        #expect(session.resetSwipeActionIfNeeded(distance: 0.08))
        #expect(session.hasSwipeActionReset)

        session.commitSwipe(distance: 0.07, newKey: action, step: 0.15) { _ in
            fireCount += 1
        }
        #expect(fireCount == 1)
        #expect(session.shouldSuppressSwipeAction(distance: 0.07))
        #expect(!session.shouldSuppressSwipeAction(distance: 0.1))

        session.commitSwipe(distance: 0.24, newKey: action, step: 0.15) { _ in
            fireCount += 1
        }
        #expect(fireCount == 2)
        #expect(!session.hasSwipeActionReset)
    }

    @Test func swipeCycleReversesWhenTheSameStepBoundaryIsUncrossed() {
        let session = MultitouchGestureSession()
        var directions: [Bool] = []
        let action = MultitouchGestureSession.ActionKey.radialSlot(0)
        session.setSwipeActivationDistance(0.08)

        session.commitSwipe(distance: 0.08, newKey: action, step: 0.15) {
            directions.append($0)
        }
        session.commitSwipe(distance: 0.231, newKey: action, step: 0.15) {
            directions.append($0)
        }
        session.commitSwipe(distance: 0.229, newKey: action, step: 0.15) {
            directions.append($0)
        }

        #expect(directions == [false, false, true])
    }

    @Test func swipeCycleFiresOnceForEveryCrossedStepInEitherDirection() {
        let session = MultitouchGestureSession()
        var directions: [Bool] = []
        let action = MultitouchGestureSession.ActionKey.radialSlot(0)
        session.setSwipeActivationDistance(0.08)

        session.commitSwipe(distance: 0.08, newKey: action, step: 0.15) {
            directions.append($0)
        }
        session.commitSwipe(distance: 0.39, newKey: action, step: 0.15) {
            directions.append($0)
        }
        session.commitSwipe(distance: 0.22, newKey: action, step: 0.15) {
            directions.append($0)
        }

        #expect(directions == [false, false, false, true, true])
    }

    @Test func magnifyCycleReversesOuterBoundaryAndResetsInsideActivationRing() {
        let session = MultitouchGestureSession()
        session.setMagnifyActivationDistance(0.2)
        var directions: [Bool] = []
        let action = gesture(kind: .magnifyIn, activationZone: .anywhere)

        session.commitMagnify(
            gesture: action,
            distance: 0.7,
            step: 0.2,
            allowsRapidRepeat: true
        ) {
            directions.append($0)
        }
        session.commitMagnify(
            gesture: action,
            distance: 0.901,
            step: 0.2,
            allowsRapidRepeat: true
        ) {
            directions.append($0)
        }
        session.commitMagnify(
            gesture: action,
            distance: 0.899,
            step: 0.2,
            allowsRapidRepeat: true
        ) {
            directions.append($0)
        }
        let didReset = session.resetMagnifyActionIfNeeded(
            distance: 0.699,
            originDistance: 0.5
        )

        #expect(didReset)
        #expect(!session.hasCommittedMagnifyAction)
        #expect(directions == [false, false, true])
        #expect(session.shouldSuppressMagnifyAction(distance: 0.6, originDistance: 0.5))
        #expect(!session.shouldSuppressMagnifyAction(distance: 0.701, originDistance: 0.5))

        session.commitMagnify(
            gesture: action,
            distance: 0.701,
            step: 0.2,
            allowsRapidRepeat: true
        ) {
            directions.append($0)
        }
        #expect(directions == [false, false, true, false])
    }

    @Test func oneShotMagnifyClearsOnRetractAndSelectsAgain() {
        let session = MultitouchGestureSession()
        var fires = 0
        let action = gesture(kind: .magnifyIn, activationZone: .anywhere)

        session.commitMagnify(
            gesture: action,
            distance: 0.7,
            step: 0.2,
            allowsRapidRepeat: false
        ) { _ in
            fires += 1
        }

        #expect(session.clearMagnifyAction())
        #expect(!session.hasCommittedMagnifyAction)
        #expect(!session.clearMagnifyAction())

        session.commitMagnify(
            gesture: action,
            distance: 0.7,
            step: 0.2,
            allowsRapidRepeat: false
        ) { _ in
            fires += 1
        }

        #expect(fires == 2)
        #expect(session.hasCommittedMagnifyAction)
    }

    @Test func magnifyRepeatsStepFromWhereTheActionWasSelected() {
        let session = MultitouchGestureSession()
        var fires = 0
        let action = gesture(kind: .magnifyIn, activationZone: .anywhere)

        for distance in [0.6, 0.79, 0.801, 1.001] {
            session.commitMagnify(
                gesture: action,
                distance: distance,
                step: 0.2,
                allowsRapidRepeat: true
            ) { _ in
                fires += 1
            }
            if distance == 0.79 {
                #expect(fires == 1)
            }
        }

        #expect(fires == 3)
    }

    @Test func radialMagnifyFiresOnceForEveryCrossedStepInEitherDirection() {
        let session = MultitouchGestureSession()
        session.setMagnifyActivationDistance(0.2)
        var directions: [Bool] = []

        session.commitRadialMagnify(distance: 0.7, originDistance: 0.5, step: 0.2) {
            directions.append($0)
        }
        session.commitRadialMagnify(distance: 1.101, originDistance: 0.5, step: 0.2) {
            directions.append($0)
        }
        session.commitRadialMagnify(distance: 0.899, originDistance: 0.5, step: 0.2) {
            directions.append($0)
        }
        let didReset = session.resetMagnifyActionIfNeeded(
            distance: 0.699,
            originDistance: 0.5
        )

        #expect(didReset)
        #expect(!session.hasCommittedMagnifyAction)
        #expect(directions == [false, false, false, true, true])
    }

    private func gesture(
        fingerCount: Int = 3,
        kind: GestureBinding.Kind,
        activationZone: GestureBinding.ActivationZone
    ) -> GestureBinding {
        GestureBinding(
            fingerCount: fingerCount,
            kind: kind,
            action: .singleAction(.action(.init(.maximize))),
            activationZone: activationZone
        )
    }
}
