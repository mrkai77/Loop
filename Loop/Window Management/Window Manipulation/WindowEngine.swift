//
//  WindowEngine.swift
//  Loop
//
//  Created by Kai Azim on 2023-06-16.
//

import Defaults
import Scribe
import SwiftUI

/// Handles the low-level resize operations for windows.
/// Use `WindowActionEngine.apply()` as the main entry point for executing window actions.
@Loggable(style: .static)
enum WindowEngine {
    /// Performs the actual resize operation on a window.
    /// This is an internal method - callers should use `WindowActionEngine.apply()` instead.
    static func performResize(context: ResizeContext) async throws {
        // Immediately return for no-op or focus-only actions
        guard let window = context.window,
              !context.action.direction.isNoOp,
              !context.action.direction.willFocusWindow
        else {
            return
        }

        // Quick actions are handled by WindowActionEngine
        let quickActions: [WindowDirection] = [.hide, .close, .minimize, .fullscreen, .minimizeOthers]
        guard !quickActions.contains(context.action.direction) else { return }

        if context.resolvedWindowProperties == nil {
            await context.refreshResolvedState()
        }

        let willChangeScreens = ScreenUtility.screenContaining(window) != context.screen
        let targetFrame = context.getTargetFrame().padded
        log.info("Resizing \(window) to \(targetFrame)")

        // Baselines for adjacent-edge coupling, captured before any mutation so the window
        // list and occlusion state still describe the layout the resize started from.
        // Actions that only move the window, and undo, can never couple: skip their scan.
        let direction = context.action.direction
        let couplingEnabled = Defaults[.resizeAdjacentWindows]
            && !willChangeScreens
            && direction != .undo
            && !direction.willMove
            && !direction.willCenter
            && !direction.willChangeSpace
        let originalFrame = couplingEnabled ? window.frame : nil
        // Geometry pre-filter: only windows that could be flush with an edge moving between
        // the original and target layout get built (AX); the rest is window-server only.
        let scanMargin = AdjacentWindowCoupling.effectiveTolerance()
            + AdjacentWindowCoupling.effectiveGap(for: context.screen)
        let couplingRegion = originalFrame.map { $0.union(targetFrame).insetBy(dx: -scanMargin, dy: -scanMargin) }
        let couplingScan: AdjacentWindowCoupling.WindowScan?
        if couplingEnabled {
            let stashedIDs = await MainActor.run { StashManager.shared.stashedWindowIDs }
            couplingScan = AdjacentWindowCoupling.scanWindows(
                stashedIDs: stashedIDs,
                region: couplingRegion
            )
        } else {
            couplingScan = nil
        }

        // Record first frame if needed
        await WindowRecords.shared.recordFirstIfNeeded(
            for: window,
            resolvedProperties: context.resolvedWindowProperties
        )

        let storeAsFrame = WindowRecords.shared.shouldStoreAsFinalFrame(context.action)

        // If this action doesn't require storage as a frame, then record it beforehand.
        // Otherwise, this action will be recorded *after* resizing, such that its final frame is considered if undoing.
        if !storeAsFrame {
            await WindowRecords.shared.record(
                window,
                resolvedProperties: context.resolvedWindowProperties,
                context.action
            )
        }

        let useSystemWM: Bool = if #available(macOS 15, *) {
            Defaults[.useSystemWindowManagerWhenAvailable]
        } else {
            false
        }

        if Defaults[.focusWindowOnResize] || useSystemWM {
            await window.focus()
        }

        // Without the preview, windows resize live with the cursor, so moving it would fight the user
        if Defaults[.moveCursorWithWindow], Defaults[.previewVisibility] {
            CGWarpMouseCursorPosition(targetFrame.center)
        }

        let finalFrame: CGRect
        let usedSystemWindowManager: Bool

        // Attempt system window manager if possible
        if !willChangeScreens, useSystemWM,
           #available(macOS 15, *),
           await resizeWithSystemWindowManager(window: window, to: context.action) {
            finalFrame = window.frame
            usedSystemWindowManager = true
        } else {
            usedSystemWindowManager = false
            if context.resolvedWindowProperties?.isFullscreen ?? true {
                // Otherwise, we obviously need to disable fullscreen to resize the window
                window.fullscreen = false
            }

            let shouldAnimate = shouldAnimateResize(
                for: window,
                resolvedProperties: context.resolvedWindowProperties
            )

            do {
                finalFrame = try await resizeWindow(
                    window,
                    targetFrame: targetFrame,
                    bounds: context.paddedBounds,
                    willChangeScreens: willChangeScreens,
                    animate: shouldAnimate,
                    resolvedProperties: context.resolvedWindowProperties
                )
            } catch {
                log.error(error.localizedDescription)
                finalFrame = window.frame
            }
        }

        let postResizeProperties = context.resolvedWindowProperties.map {
            Window.ResolvedProperties(updating: finalFrame, from: $0)
        }

        // Record post-resize actions (replaces former defer block)
        if context.action.direction == .undo {
            await WindowRecords.shared.removeLastAction(for: window)
        } else if storeAsFrame {
            await WindowRecords.shared.record(
                window,
                resolvedProperties: postResizeProperties,
                context.action
            )
        }

        // Adjacent-edge coupling: when the resize moved an edge that is flush with another
        // window, move that window's shared border along too (opt-in via `resizeAdjacentWindows`).
        // Pure moves don't couple: only an actual resize may drag a shared border along.
        // Cancelled resizes and the system window manager path never couple: the former's
        // finalFrame is the interrupted frame, the latter's is read before macOS resizes.
        if !Task.isCancelled, !usedSystemWindowManager,
           let originalFrame, let couplingScan,
           direction != .undo,
           AdjacentEdgeMath.isResize(from: originalFrame, to: finalFrame),
           let screen = context.screen {
            await AdjacentWindowCoupling.apply(
                window: window,
                originalFrame: originalFrame,
                targetFrame: finalFrame,
                screen: screen,
                bounds: context.paddedBounds,
                scan: couplingScan
            )
        }

        // Update the snapshot
        if let postResizeProperties {
            context.resolvedWindowProperties = postResizeProperties
        }
        context.lastAppliedFrame = finalFrame
        context.resolvedRecord = await WindowRecords.ResolvedRecord(for: window)

        if let screen = context.screen {
            await StashManager.shared.onWindowResized(
                action: context.action,
                window: window,
                screen: screen
            )
        }
    }

    // MARK: - System Window Manager

    @available(macOS 15, *)
    private static func resizeWithSystemWindowManager(
        window: Window,
        to action: WindowAction
    ) async -> Bool {
        var action = action

        if action.direction == .undo, let lastAction = await WindowRecords.shared.getLastAction(for: window) {
            action = lastAction
        }

        guard
            let systemAction = action.direction.systemEquivalent,
            let app = window.nsRunningApplication,
            app == NSWorkspace.shared.frontmostApplication,
            let axMenuItem = try? systemAction.getItem(for: app),
            (try? axMenuItem.getValue(.enabled)) == true
        else {
            log.info("System action not available for \(action.direction.debugDescription) on \(window.title ?? "<unknown>")")
            return false
        }

        try? axMenuItem.performAction(.press)
        return true
    }

    // MARK: - Animation Checks

    private static func shouldAnimateResize(
        for window: Window,
        resolvedProperties: Window.ResolvedProperties?
    ) -> Bool {
        if resolvedProperties?.isEnhancedUserInterface ?? window.enhancedUserInterface { return false }
        // When integrated with the macOS window manager, follow its animation setting, including for screen changes
        if #available(macOS 15, *), Defaults[.useSystemWindowManagerWhenAvailable] {
            return SystemWindowManager.MoveAndResize.enableAnimations
        }
        if !Defaults[.animateWindowResizes] { return false }
        if ProcessInfo.processInfo.isLowPowerModeEnabled, !Defaults[.ignoreLowPowerMode] { return false }
        return true
    }

    // MARK: - Window Resize

    private static func resizeWindow(
        _ window: Window,
        targetFrame: CGRect,
        bounds: CGRect,
        willChangeScreens: Bool,
        animate: Bool,
        resolvedProperties: Window.ResolvedProperties? = nil
    ) async throws -> CGRect {
        let actualFrame: CGRect

        if animate {
            try await window.setFrameAnimated(targetFrame, bounds: bounds, resolvedProperties: resolvedProperties)
            actualFrame = window.frame
        } else {
            let placement = Window.FramePlacement(bounds: bounds, willChangeScreens: willChangeScreens)
            await window.setFrame(targetFrame, placement: placement, resolvedProperties: resolvedProperties)
            try Task.checkCancellation()

            var frameAfterResize = window.frame
            if !frameAfterResize.approximatelyEqual(to: targetFrame) {
                await window.setFrame(targetFrame, placement: placement, resolvedProperties: resolvedProperties)
                try Task.checkCancellation()
                frameAfterResize = window.frame
            }

            // Right after a window moves to another display, macOS can still size it against the old one,
            // while reporting the requested size until it catches up. Like Rectangle, try again once it's settled:
            // https://github.com/rxhanson/Rectangle/blob/adbc8a0560367a6c0a56b2e8ae6f39a24740ab14/Rectangle/Managers/WindowManager.swift#L303-L307
            if willChangeScreens {
                try await Task.sleep(for: .milliseconds(25))
                frameAfterResize = window.frame
                if !frameAfterResize.approximatelyEqual(to: targetFrame) {
                    await window.setFrame(targetFrame, placement: placement, resolvedProperties: resolvedProperties)
                    try Task.checkCancellation()
                    frameAfterResize = window.frame
                }
            }
            actualFrame = frameAfterResize
        }

        return handleSizeConstrainedWindow(
            window: window,
            actualFrame: actualFrame,
            targetFrame: targetFrame,
            bounds: bounds,
            resolvedProperties: resolvedProperties
        )
    }

    // MARK: - Size Constraints

    private static func handleSizeConstrainedWindow(
        window: Window,
        actualFrame: CGRect,
        targetFrame: CGRect,
        bounds: CGRect,
        resolvedProperties: Window.ResolvedProperties?
    ) -> CGRect {
        guard !window.isOwnWindow, bounds != .zero else {
            return actualFrame
        }

        // Some windows have size constraints such as fixed aspect ratios, fixed width,
        // fixed height, etc. When that happens, preserve the intended anchor by
        // re-positioning the resulting frame after the resize completes.
        guard !actualFrame.size.approximatelyEqual(to: targetFrame.size, tolerance: 2) else {
            return actualFrame
        }

        let targetEdges = targetFrame.getEdgesTouchingBounds(bounds)
        let correctedFrame = anchoredFrame(
            for: actualFrame.size,
            within: targetFrame,
            targetEdges: targetEdges,
            bounds: bounds
        )

        guard !actualFrame.origin.approximatelyEqual(to: correctedFrame.origin, tolerance: 1) else {
            return actualFrame
        }

        window.performFrameAdjustment(resolvedProperties: resolvedProperties) { writer in
            writer.setPosition(correctedFrame.origin)
        }
        return correctedFrame
    }

    /// Whether to resize before moving, picking whichever order keeps more of the window on screen in between.
    /// Based on Rectangle's `ImmediateFrameOrder` located here :)
    ///  https://github.com/rxhanson/Rectangle/blob/adbc8a0560367a6c0a56b2e8ae6f39a24740ab14/Rectangle/WindowMover/StandardWindowMover.swift#L38-L52
    static func shouldSizeFirst(
        from current: CGRect,
        to target: CGRect,
        within bounds: CGRect,
        willChangeScreens: Bool
    ) -> Bool {
        // Moving at the old size can resize the window against the Dock or the new screen's edge
        if willChangeScreens {
            return true
        }

        guard !current.size.approximatelyEqual(to: target.size, tolerance: 1) else {
            return false
        }

        guard bounds.size.area > 0 else {
            return false
        }

        // Same for a window that's already partly off screen
        if !bounds.insetBy(dx: -1, dy: -1).contains(current) {
            return true
        }

        let sizedFirst = overflow(of: CGRect(origin: current.origin, size: target.size), outside: bounds)
        let movedFirst = overflow(of: CGRect(origin: target.origin, size: current.size), outside: bounds)
        if abs(sizedFirst - movedFirst) > 1 {
            return sizedFirst < movedFirst
        }

        return true
    }

    /// The origin to move to after sizing first, anchored to the size the app accepted.
    /// A smaller size may only be the old position clamping it, so that's left to `handleSizeConstrainedWindow`.
    static func origin(
        afterAccepting acceptedSize: CGSize,
        for targetFrame: CGRect,
        within bounds: CGRect
    ) -> CGPoint {
        let placedSize = CGSize(
            width: max(acceptedSize.width, targetFrame.width),
            height: max(acceptedSize.height, targetFrame.height)
        )

        guard !placedSize.approximatelyEqual(to: targetFrame.size, tolerance: 2),
              placedSize.width <= bounds.width,
              placedSize.height <= bounds.height
        else {
            return targetFrame.origin
        }

        return anchoredFrame(
            for: placedSize,
            within: targetFrame,
            targetEdges: targetFrame.getEdgesTouchingBounds(bounds),
            bounds: bounds
        ).origin
    }

    private static func overflow(of frame: CGRect, outside bounds: CGRect) -> CGFloat {
        max(0, bounds.minX - frame.minX) + max(0, frame.maxX - bounds.maxX)
            + max(0, bounds.minY - frame.minY) + max(0, frame.maxY - bounds.maxY)
    }

    static func anchoredFrame(
        for actualSize: CGSize,
        within requestedFrame: CGRect,
        targetEdges: Edge.Set,
        bounds: CGRect
    ) -> CGRect {
        var frame = CGRect(origin: requestedFrame.origin, size: actualSize)

        if targetEdges.contains(.leading), targetEdges.contains(.trailing) {
            frame.origin.x = requestedFrame.midX - actualSize.width / 2
        } else if targetEdges.contains(.leading) {
            frame.origin.x = requestedFrame.minX
        } else if targetEdges.contains(.trailing) {
            frame.origin.x = requestedFrame.maxX - actualSize.width
        } else {
            frame.origin.x = requestedFrame.midX - actualSize.width / 2
        }

        if targetEdges.contains(.top), targetEdges.contains(.bottom) {
            frame.origin.y = requestedFrame.midY - actualSize.height / 2
        } else if targetEdges.contains(.top) {
            frame.origin.y = requestedFrame.minY
        } else if targetEdges.contains(.bottom) {
            frame.origin.y = requestedFrame.maxY - actualSize.height
        } else {
            frame.origin.y = requestedFrame.midY - actualSize.height / 2
        }

        return frame.pushInside(bounds)
    }

    static func shouldAnchorDuringAnimation(
        actualSize: CGSize,
        requestedSize: CGSize,
        tolerance: CGFloat = 2
    ) -> Bool {
        guard !actualSize.approximatelyEqual(to: requestedSize, tolerance: tolerance) else {
            return false
        }

        // Only compensate during animation when the app ended up smaller than the
        // requested frame (fixed aspect ratio, fixed width, fixed height, etc.)
        // If the app stays larger because of a minimum size, preserving the
        // requested motion avoids visible jitter while shrinking/moving
        return actualSize.width <= requestedSize.width + tolerance &&
            actualSize.height <= requestedSize.height + tolerance
    }
}
