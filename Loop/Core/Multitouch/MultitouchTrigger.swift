//
//  MultitouchTrigger.swift
//  Loop
//
//  Created by Kai Azim on 2026-01-30.
//

import AppKit
import Defaults
import Scribe
import Subsurface
import SwiftUI

@Loggable
@MainActor
final class MultitouchTrigger {
    private let openCallback: (WindowAction, TargetWindow) async throws -> LoopOpenResult
    private let closeCallback: (Bool) -> ()
    private let changeActionCallback: (WindowAction, _ reverse: Bool, _ canAdvanceCycle: Bool) -> ()
    private let checkIfLoopOpen: () -> Bool
    private let canSelectWithoutWindow: (WindowAction) -> Bool

    private let gestureMonitor = SubsurfaceMonitor()
    private(set) lazy var systemGestureFilter = SystemGestureFilter(
        gestureMonitor: gestureMonitor,
        isCursorInTitlebar: { [weak self] touchID in self?.targetResolver.isCursorInTitlebar(touchID: touchID) ?? false },
        isCursorOverExcludedApp: { [weak self] touchID in self?.targetResolver.isCursorOverExcludedApp(touchID: touchID) ?? false }
    )
    private lazy var gestureBlocker = MultitouchGestureBlocker(systemGestureFilter: systemGestureFilter)

    #if DEBUG
        let debugOverlayController = GestureDebugOverlayController()
        private var debugContactsTask: Task<(), Never>?
    #endif
    lazy var recognizerRegistry = MultitouchRecognizerRegistry(
        gestureMonitor: gestureMonitor
    ) { [weak self] event, fingerCount in
        guard let self else { return }
        await handleGestureEvent(event, fingerCount: fingerCount)
    }

    let targetResolver = MultitouchTargetResolver()

    private var gesturesObservationTask: Task<(), Never>?
    private var isStarted = false

    /// Swipe repeats are this far apart, in millimetres.
    let swipeStepSize: CGFloat = 20
    /// Pinch repeats are this far apart, in millimetres.
    let magnifyStepSize: CGFloat = 18

    var radialMenuActions: [RadialMenuBinding] {
        WindowActionCache.shared.linkResolver.radialMenuActions
    }

    private static let unresolvedLinkAction: WindowAction = .init(.noAction)

    init(
        openCallback: @escaping (WindowAction, TargetWindow) async throws -> LoopOpenResult,
        closeCallback: @escaping (Bool) -> (),
        changeAction: @escaping (WindowAction, _ reverse: Bool, _ canAdvanceCycle: Bool) -> (),
        checkIfLoopOpen: @escaping () -> Bool,
        canSelectWithoutWindow: @escaping (WindowAction) -> Bool
    ) {
        self.openCallback = openCallback
        self.closeCallback = closeCallback
        self.changeActionCallback = changeAction
        self.checkIfLoopOpen = checkIfLoopOpen
        self.canSelectWithoutWindow = canSelectWithoutWindow
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        rebuildRecognizers()

        gesturesObservationTask = Task { [weak self] in
            for await _ in Defaults.updates(.gestures, initial: false) {
                guard !Task.isCancelled, let self else { break }
                rebuildRecognizers()
            }
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false

        gesturesObservationTask?.cancel()
        gesturesObservationTask = nil

        stopGestureMonitors()
        #if DEBUG
            closeDebugOverlay(force: true)
        #endif
        handleStopResults(recognizerRegistry.stopAll())
        targetResolver.reset()
    }

    private func stopGestureMonitors() {
        gestureBlocker.stop()
        systemGestureFilter.stop()
        gestureMonitor.stop()
    }

    func shutdown() {
        stop()
    }

    private func updateSystemGestureFilter() {
        guard isStarted, recognizerRegistry.hasRecognizers else {
            systemGestureFilter.stop()
            return
        }

        systemGestureFilter.start(claiming: SystemGestureFilter.claims(for: Defaults[.gestures]))
    }

    private func rebuildRecognizers() {
        #if DEBUG
            closeDebugOverlay(force: true)
        #endif
        handleStopResults(recognizerRegistry.rebuild(with: Defaults[.gestures]))
        // Stopping the monitor finishes the contact streams of recognizers the rebuild keeps.
        if recognizerRegistry.hasRecognizers {
            gestureMonitor.start()
            gestureBlocker.start()
        } else {
            stopGestureMonitors()
        }
        updateSystemGestureFilter()
    }

    private func handleStopResults(_ stopResults: [MultitouchRecognizerRegistry.StopResult]) {
        #if DEBUG
            if !stopResults.isEmpty {
                closeDebugOverlay(force: true)
            }
        #endif
        for stopResult in stopResults {
            if stopResult.didOpenLoopWithGesture {
                closeCallback(false)
            }
            if stopResult.didAcquireGestureBlocker {
                gestureBlocker.release()
            }
        }
    }

    private func handleGestureEvent(_ event: SubsurfaceGestureEvent, fingerCount: Int) async {
        #if DEBUG
            updateDebugOverlay(for: event)
        #endif

        switch event {
        case let .swipe(swipe):
            await handleSwipe(swipe, fingerCount: fingerCount)
        case let .magnify(magnify):
            await handleMagnify(magnify, fingerCount: fingerCount)
        case .determining:
            await handleEarlyRadialMenuGesture(phase: .determining, fingerCount: fingerCount)
        case .unresolvedEnded:
            await handleEarlyRadialMenuGesture(phase: event.phase, fingerCount: fingerCount)
        case let .rotation(rotation):
            await handleEarlyRadialMenuGesture(phase: rotation.phase, fingerCount: fingerCount)
        }
    }

    /// Begins a gesture session by resolving its target window and blocking trackpad events.
    @discardableResult
    func handleGestureBegan(fingerCount: Int, gesture: GestureBinding) -> Bool {
        guard let session = recognizerRegistry.session(for: fingerCount),
              session.shouldAttemptBegin(with: gesture)
        else {
            return false
        }

        let resolvedAction = resolvedWindowAction(from: gesture)
        let allowsRapidRepeat = resolvedAction?.allowsRapidRepeat == true
        let activationContext = targetResolver.activationContext(
            for: gesture,
            touchID: systemGestureFilter.currentTouchID,
            allowsRapidRepeat: allowsRapidRepeat
        )

        let loopWasAlreadyOpen = checkIfLoopOpen()

        releaseGestureBlocker(for: session)

        guard systemGestureFilter.canClaimCurrentTouch(fingerCount: fingerCount) else {
            log.info("Rejected \(gesture): \(dockOwnershipRejectionReason)")
            session.abandonStroke()
            return false
        }

        guard session.begin(
            activationContext: activationContext,
            gesture: gesture,
            loopWasAlreadyOpen: loopWasAlreadyOpen,
            needsWindow: needsWindow(gesture, resolvedAction: resolvedAction, fingerCount: fingerCount, context: activationContext)
        ) else {
            if activationContext.startedOverExcludedApp {
                log.info("Rejected \(gesture): started over an excluded app")
            } else if !activationContext.allows(gesture) {
                log.info("Rejected \(gesture): titlebar-only gesture didn't start on a window's titlebar")
            } else {
                log.info("Rejected \(gesture): no target window")
            }
            systemGestureFilter.releaseCurrentTouch(fingerCount: fingerCount)
            // Keep the DEBUG overlay alive, as it follows the physical stroke
            return false
        }

        // Claimed only once accepted, so the filter never sees Loop own a stroke it's about to reject
        guard systemGestureFilter.claimCurrentTouch(fingerCount: fingerCount) else {
            log.info("Rejected \(gesture): failed to claim the touch, \(dockOwnershipRejectionReason)")
            session.reject()
            return false
        }

        let recognizer = recognizerRegistry.entry(for: fingerCount)?.recognizer
        session.setSwipeActivationDistance(recognizer?.minimumSwipeDistance)
        session.setMagnifyActivationDistance(recognizer?.minimumMagnificationDistance)

        targetResolver.rememberRepeatableWindow(
            activationContext.targetWindow,
            allowsRapidRepeat: allowsRapidRepeat
        )

        gestureBlocker.acquire()
        session.acquireGestureBlocker()
        return true
    }

    private var dockOwnershipRejectionReason: String {
        MissionControl.isShowing ? "Mission Control is showing" : "the Dock already owns this stroke"
    }

    private func handleEarlyRadialMenuGesture(
        phase: SubsurfaceGesturePhase,
        fingerCount: Int
    ) async {
        // Radial-menu gestures intentionally activate while Subsurface is still determining
        // the gesture. The presentation policy decides whether the no-selection state is visible.
        guard let gesture = recognizerRegistry.entry(for: fingerCount)?.radialMenuGesture else { return }

        switch phase {
        case .determining, .began, .changed:
            guard let session = recognizerRegistry.session(for: fingerCount),
                  !session.isGestureRejected
            else {
                return
            }

            if !session.hasGestureBegun {
                guard handleGestureBegan(fingerCount: fingerCount, gesture: gesture) else {
                    return
                }
            }
            _ = await activateGestureIfNeeded(fingerCount: fingerCount)

        case let .ended(reason):
            endStroke(for: fingerCount, reason: reason)

        case .cancelled:
            endStroke(for: fingerCount, reason: nil)

        default:
            break
        }
    }

    #if DEBUG
        /// Swipe and magnify updates are handled in their own handlers, after
        /// their recognizer entry is resolved.
        private func updateDebugOverlay(for event: SubsurfaceGestureEvent) {
            guard GestureDebugOverlayController.isEnabled else { return }

            switch event {
            case let .determining(centroid, fingerCount):
                // The overlay visualizes the physical stroke, even when activation
                // policy rejects its configured action (for example, a titlebar-only
                // gesture that began elsewhere).
                beginDebugGestureIfNeeded(centroid: centroid, fingerCount: fingerCount)
                debugOverlayController.updateDetermining(centroid: centroid, fingerCount: fingerCount)
            case let .unresolvedEnded(reason):
                let shouldForceClose = switch reason {
                case .lifted, .timedOut, .cancelled:
                    true
                case .fingerCountChanged:
                    false
                }
                closeDebugOverlay(force: shouldForceClose)
            case let .rotation(rotation):
                switch rotation.phase {
                case .ended(_), .cancelled:
                    closeDebugOverlay(force: true)
                default:
                    break
                }
            case .swipe, .magnify:
                break
            }
        }

        func beginDebugGestureIfNeeded(centroid: CGPoint, fingerCount: Int) {
            guard GestureDebugOverlayController.isEnabled,
                  let entry = recognizerRegistry.entry(for: fingerCount),
                  entry.radialMenuGesture != nil ||
                  !entry.directionalGestures.isEmpty ||
                  entry.magnifyOutGesture != nil ||
                  entry.magnifyInGesture != nil,
                  !debugOverlayController.model.snapshot.visible
            else {
                return
            }

            let center: CGPoint = if Defaults[.lockRadialMenuToCenter], let screen = NSScreen.main {
                CGPoint(x: screen.frame.midX, y: screen.frame.midY)
            } else {
                NSEvent.mouseLocation
            }
            let actionCount: Int = if entry.radialMenuGesture != nil {
                max(radialMenuActions.count - 1, 0)
            } else if !entry.directionalGestures.isEmpty {
                // Directional swipes always occupy the four cardinal quadrants,
                // even when only a subset of those directions has an action.
                4
            } else {
                0
            }
            debugOverlayController.begin(
                originCentroid: centroid,
                fingerCount: fingerCount,
                actionCount: actionCount,
                swipeActivation: entry.recognizer.minimumSwipeDistance,
                swipeStep: swipeStepSize,
                magnifyActivation: entry.recognizer.minimumMagnificationDistance,
                magnifyStep: magnifyStepSize,
                screenCenter: center
            )
            startDebugContactsIfNeeded()
        }

        private func startDebugContactsIfNeeded() {
            guard debugContactsTask == nil else { return }
            debugContactsTask = Task { [weak self] in
                guard let self else { return }
                for await (device, contacts) in gestureMonitor.contacts() {
                    guard !Task.isCancelled else { break }
                    debugOverlayController.updateRawContacts(
                        contacts,
                        surfaceSize: device.surfaceSize ?? SubsurfaceDevice.fallbackSurfaceSize
                    )
                }
            }
        }

        private func closeDebugOverlay(force: Bool = false) {
            debugOverlayController.close(force: force)
            guard !debugOverlayController.model.snapshot.visible else { return }
            debugContactsTask?.cancel()
            debugContactsTask = nil
        }
    #endif

    /// Opens Loop on the target window captured when the gesture session began. Radial-menu
    /// gestures call this during `.determining`, though the no-selection state may remain hidden;
    /// directional swipes activate on `.began`, while magnify gestures gate on displacement.
    func activateGestureIfNeeded(fingerCount: Int) async -> Bool {
        guard let session = recognizerRegistry.session(for: fingerCount), !session.isGestureRejected else { return false }

        if session.hasActivated { return true }

        var openedLoop = false
        if let target = session.pendingTarget {
            do {
                let result = try await openCallback(.init(.noSelection), target)
                openedLoop = result == .opened
            } catch {
                log.info("Failed to open Loop for \(fingerCount)-finger gesture: \(error.localizedDescription)")
                if recognizerRegistry.contains(session: session, for: fingerCount) {
                    session.reject()
                    releaseGestureBlocker(for: session)
                    systemGestureFilter.releaseCurrentTouch(fingerCount: fingerCount)
                }
                #if DEBUG
                    closeDebugOverlay(force: true)
                #endif
                return false
            }
        }

        guard recognizerRegistry.contains(session: session, for: fingerCount) else {
            if openedLoop {
                closeCallback(true)
            }
            return false
        }
        session.markActivated(openedLoop: openedLoop)
        return true
    }

    /// An added finger starts a different gesture, so it force-closes Loop
    func endStroke(for fingerCount: Int, reason: SubsurfaceGestureEvent.GestureEndReason?) {
        resetLoopState(for: fingerCount, forceClose: reason == .fingerCountChanged(.increased))
    }

    /// - Parameter endsStroke: false when Loop abandons a stroke still in progress, keeping it locked
    func resetLoopState(for fingerCount: Int, forceClose: Bool = false, endsStroke: Bool = true) {
        guard let session = recognizerRegistry.session(for: fingerCount) else {
            return
        }

        if session.didOpenLoopWithThisGesture {
            closeCallback(forceClose)
        }

        releaseGestureBlocker(for: session)
        if endsStroke {
            session.reset()
        } else {
            session.abandonStroke()
        }
        #if DEBUG
            closeDebugOverlay(force: true)
        #endif
    }

    @discardableResult
    func resetSwipeActionIfNeeded(fingerCount: Int, distance: CGFloat) -> Bool {
        guard let session = recognizerRegistry.session(for: fingerCount) else {
            return false
        }

        if session.resetSwipeActionIfNeeded(distance: distance) {
            clearActionSelection()
            #if DEBUG
                debugOverlayController.recordSwipeActionReset()
            #endif
            return true
        }

        return session.shouldSuppressSwipeAction(distance: distance)
    }

    @discardableResult
    func resetMagnifyActionIfNeeded(fingerCount: Int, distance: CGFloat, originDistance: CGFloat) -> Bool {
        guard let session = recognizerRegistry.session(for: fingerCount) else {
            return false
        }

        if session.resetMagnifyActionIfNeeded(distance: distance, originDistance: originDistance) {
            clearActionSelection()
            #if DEBUG
                debugOverlayController.recordMagnifyActionReset()
            #endif
            return true
        }

        return session.shouldSuppressMagnifyAction(distance: distance, originDistance: originDistance)
    }

    private func releaseGestureBlocker(for session: MultitouchGestureSession) {
        if session.releaseGestureBlocker() {
            gestureBlocker.release()
        }
    }
}

// MARK: - Actions

extension MultitouchTrigger {
    func clearActionSelection() {
        changeAction(.init(.noSelection))
    }

    private func changeAction(_ action: WindowAction, reverse: Bool = false, canAdvanceCycle: Bool = true) {
        changeActionCallback(action, reverse, canAdvanceCycle)
    }

    func isCycleAction(_ gesture: GestureBinding) -> Bool {
        resolvedWindowAction(from: gesture)?.direction == .cycle
    }

    func triggerRadialMenuAction(
        at index: Int,
        from actions: ArraySlice<RadialMenuBinding>,
        reverse: Bool = false,
        canAdvanceCycle: Bool = true
    ) {
        guard actions.indices.contains(index) else { return }
        let action = actions[index]

        changeAction(resolve(action), reverse: reverse, canAdvanceCycle: canAdvanceCycle)
    }

    /// A radial menu only needs a window if none of its slots or eligible directional overrides can run without one
    private func needsWindow(
        _ gesture: GestureBinding,
        resolvedAction: WindowAction?,
        fingerCount: Int,
        context: MultitouchGestureActivationContext
    ) -> Bool {
        if let resolvedAction { return !canSelectWithoutWindow(resolvedAction) }
        guard gesture.kind == .radialMenu else { return true }
        let entry = recognizerRegistry.entry(for: fingerCount)
        let overrides = ((entry?.directionalGestures ?? []) + [entry?.magnifyInGesture, entry?.magnifyOutGesture].compactMap(\.self))
            .filter(context.allows)
        let reachable = radialMenuActions.map(resolve) + overrides.compactMap(resolvedWindowAction)
        return !reachable.contains(where: canSelectWithoutWindow)
    }

    func resolvedWindowAction(from gesture: GestureBinding) -> WindowAction? {
        guard gesture.bindingTarget != nil else { return nil }
        return resolve(gesture)
    }

    func triggerSingleAction(from gesture: GestureBinding, reverse: Bool = false, canAdvanceCycle: Bool = true) {
        guard let resolvedAction = resolvedWindowAction(from: gesture) else { return }
        changeAction(resolvedAction, reverse: reverse, canAdvanceCycle: canAdvanceCycle)
    }

    func triggerSwitchedGesture(_ gesture: GestureBinding, session: MultitouchGestureSession) {
        triggerSingleAction(from: gesture, canAdvanceCycle: !session.isRevisitingAction)

        if case let .window(window)? = session.pendingTarget,
           resolvedWindowAction(from: gesture)?.allowsRapidRepeat == true {
            targetResolver.rememberRepeatableWindow(window, allowsRapidRepeat: true)
        }
    }

    private func resolve(_ binding: some ActionBinding) -> WindowAction {
        if let action = binding.resolvedAction(with: WindowActionCache.shared.linkResolver) {
            return action
        }
        log.warn("Binding links to \(binding.bindingTarget?.link.map(String.init(describing:)) ?? "a binding") that no longer exists")
        return Self.unresolvedLinkAction
    }
}
