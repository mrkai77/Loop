//
//  WindowDragManager.swift
//  Loop
//
//  Created by Kai Azim on 2023-09-04.
//

import Defaults
import Scribe
import SwiftUI

@Loggable
@MainActor
final class WindowDragManager {
    static let shared = WindowDragManager()
    private init() {}

    private var resizeContext: ResizeContext?
    private var initialWindowFrame: CGRect?
    private var adjacentResizeTracker: AdjacentResizeTracker?

    /// This is to avoid repeated window resolution attempts during a non-window drag (e.g. in games).
    private var didFailToResolveDraggedWindow: Bool = false

    private let previewController = PreviewController()

    private var leftMouseDownMonitor: PassiveEventMonitor?
    private var leftMouseDraggedMonitor: PassiveEventMonitor?
    private var leftMouseUpMonitor: PassiveEventMonitor?

    /// Where the click landed and what it hit, so a tracker created later in the drag starts
    /// from the gesture's beginning instead of from an already-moved frame
    private var dragStartCursor: CGPoint?
    private var dragStartWindowID: CGWindowID?
    private var dragStartWindowFrame: CGRect?

    private var determineDraggedWindowTask: Task<(), Never>?
    private var adjacentResizeObserverTask: Task<(), Never>?
    private var accessibilityCheckerTask: Task<(), Never>?
    private var missionControlSyncTask: Task<(), Never>?

    private var currentMousePosition: CGPoint {
        NSEvent.mouseLocation.flipY(screen: NSScreen.screens[0])
    }

    /// This is to avoid running global drag logic unless a feature actually depends on it.
    private var shouldMonitorDragActions: Bool {
        Defaults[.windowSnapping] ||
            Defaults[.restoreWindowFrameOnDrag] ||
            Defaults[.resizeAdjacentWindows] ||
            !Defaults[.stashManagerStashedWindows].isEmpty
    }

    func addObservers() {
        accessibilityCheckerTask = Task(priority: .background) { [weak self] in
            for await status in AccessibilityManager.shared.stream(initial: true) {
                guard let self, !Task.isCancelled else {
                    return
                }

                if status {
                    setupListeners()
                } else {
                    removeListeners()
                }
            }
        }

        // The mouse-down monitor is the only listener that depends on this setting; the
        // dragged/up listeners stay tied to accessibility access so toggling the setting
        // can never tear down snapping, restore-on-drag or stash monitoring
        adjacentResizeObserverTask = Task {
            for await enabled in Defaults.updates(.resizeAdjacentWindows) {
                guard !Task.isCancelled else { return }

                if enabled {
                    if leftMouseDownMonitor == nil, leftMouseDraggedMonitor != nil {
                        startLeftMouseDownMonitor()
                    }
                } else {
                    leftMouseDownMonitor?.stop()
                    leftMouseDownMonitor = nil
                }
            }
        }

        // macOS 15 added its own setting for this, which also covers fast drags that the cursor warp can't catch
        if #available(macOS 15, *) {
            missionControlSyncTask = Task {
                for await suppress in Defaults.updates(.suppressMissionControlOnTopDrag) {
                    guard !Task.isCancelled else { return }

                    if SystemWindowManager.MissionControl.enteredByTopWindowDrag == suppress {
                        SystemWindowManager.MissionControl.enteredByTopWindowDrag = !suppress
                    }
                }
            }
        }
    }

    func shutdown() {
        accessibilityCheckerTask?.cancel()
        accessibilityCheckerTask = nil
        missionControlSyncTask?.cancel()
        missionControlSyncTask = nil
        adjacentResizeObserverTask?.cancel()
        adjacentResizeObserverTask = nil
        removeListeners()
        resetDragState()
        previewController.close()
    }

    private func setupListeners() {
        removeListeners()

        let leftMouseDraggedMonitor = PassiveEventMonitor(
            "snapping_left_mouse_dragged_monitor",
            events: [.leftMouseDragged],
            callback: leftMouseDragged
        )

        let leftMouseUpMonitor = PassiveEventMonitor(
            "snapping_left_mouse_up_monitor",
            events: [.leftMouseUp],
            callback: leftMouseUp
        )

        leftMouseDraggedMonitor.start()
        leftMouseUpMonitor.start()

        self.leftMouseDraggedMonitor = leftMouseDraggedMonitor
        self.leftMouseUpMonitor = leftMouseUpMonitor

        if Defaults[.resizeAdjacentWindows] {
            startLeftMouseDownMonitor()
        }
    }

    private func startLeftMouseDownMonitor() {
        // Resolving the edge and the window on mouse-down gives a clean baseline before the
        // first drag event, so a fast first movement can't be missed
        let leftMouseDownMonitor = PassiveEventMonitor(
            "adjacent_resize_left_mouse_down_monitor",
            events: [.leftMouseDown],
            callback: leftMouseDown
        )

        leftMouseDownMonitor.start()
        self.leftMouseDownMonitor = leftMouseDownMonitor
    }

    private func removeListeners() {
        leftMouseDownMonitor?.stop()
        leftMouseUpMonitor?.stop()
        leftMouseDraggedMonitor?.stop()

        leftMouseDownMonitor = nil
        leftMouseUpMonitor = nil
        leftMouseDraggedMonitor = nil
    }

    private func leftMouseDown(_ event: CGEvent) {
        // Only the location is read here, on the tap's thread: the window scan and AX reads
        // below are too slow to run on the thread the keyboard taps share
        let cursor = event.location

        Task {
            guard Defaults[.resizeAdjacentWindows] else {
                return
            }

            // A tracker left over from an earlier drag must never handle this one
            if adjacentResizeTracker != nil {
                log.debug("Adjacent resize: discarding the tracker of the previous drag")
                adjacentResizeTracker?.stopResync()
                adjacentResizeTracker = nil
            }

            // Resolve the window before the drag moves anything. A CGEvent location is already
            // in the global top-left space that window frames use — only NSEvent.mouseLocation
            // needs flipping.
            let window = WindowUtility.windowAtPosition(cursor)
            dragStartCursor = cursor
            dragStartWindowID = window?.cgWindowID
            dragStartWindowFrame = window?.frame
            log.debug("Adjacent resize: mouse down at \(cursor)")
            adjacentResizeTracker = AdjacentResizeTracker(
                window: window,
                cursor: cursor,
                stashedIDs: StashManager.shared.stashedWindowIDs,
                initialFrame: dragStartWindowFrame
            )
        }
    }

    private func leftMouseDragged(event _: CGEvent) {
        guard shouldMonitorDragActions else {
            return
        }

        Task {
            // Process window (only ONCE during a window drag)
            if resizeContext == nil, !didFailToResolveDraggedWindow {
                setCurrentDraggingWindow()
            }

            adjacentResizeTracker?.tick()

            if let window = resizeContext?.window,
               let initialFrame = initialWindowFrame,
               hasWindowResized(window.frame, initialFrame) {
                if hasWindowMoved(window.frame, initialFrame) {
                    if Defaults[.restoreWindowFrameOnDrag] {
                        await restoreInitialWindowSize(window)
                    }

                    if Defaults[.windowSnapping] {
                        // Only warp cursor away from top edge if top snap area is enabled.
                        // On macOS 15+, the Dock’s own setting is synced instead (see `addObservers`)
                        if #unavailable(macOS 15),
                           Defaults[.suppressMissionControlOnTopDrag],
                           let frame = NSScreen.main?.displayBounds,
                           let mouseLocation = CGEvent.mouseLocation,
                           mouseLocation.y == frame.minY {
                            let newOrigin = CGPoint(x: mouseLocation.x, y: frame.minY + 1)
                            CGWarpMouseCursorPosition(newOrigin)
                        }

                        processSnapAction()
                    }
                }

                StashManager.shared.onWindowManipulated(window.cgWindowID)
                await WindowRecords.shared.eraseRecords(for: window)
            }
        }
    }

    private func leftMouseUp(_: CGEvent) {
        guard shouldMonitorDragActions else {
            return
        }

        Task {
            // Capture the ended drag's state and reset before any await, so a new drag started
            // while the snap animates is never finished or cleared by this mouse-up. The tracker
            // is nilled directly, not via resetDragState(), so finish() still owns the resync stop.
            let tracker = adjacentResizeTracker
            adjacentResizeTracker = nil
            let context = resizeContext
            let initialFrame = initialWindowFrame
            resetDragState()

            previewController.close()

            // Snapping is only one of the features that monitors drags; resetting the drag
            // state matters for all of them (adjacent resize coupling in particular), so the
            // snap apply is the only part gated on the setting.
            if Defaults[.windowSnapping],
               let context,
               !context.action.direction.isNoOp,
               let window = context.window,
               let initialFrame,
               hasWindowMoved(window.frame, initialFrame) {
                do {
                    _ = try await WindowActionEngine.shared.apply(context: context)
                } catch {
                    log.error("Failed to snap window: \(error.localizedDescription)")
                }
            }

            // Close any gap the app's final frame left behind before dropping the tracker
            if let tracker {
                await tracker.finish()
            }
        }
    }

    private func setCurrentDraggingWindow() {
        guard determineDraggedWindowTask == nil else {
            return
        }

        determineDraggedWindowTask = Task {
            defer {
                determineDraggedWindowTask = nil
            }

            guard let window = WindowUtility.windowAtPosition(currentMousePosition),
                  !window.isAppExcluded
            else {
                didFailToResolveDraggedWindow = true
                return
            }

            initialWindowFrame = window.frame

            let context = ResizeContext(
                window: window,
                initialMousePosition: currentMousePosition
            )
            await context.refreshResolvedState()
            self.resizeContext = context
            if self.adjacentResizeTracker == nil {
                let cursor = self.dragStartCursor ?? self.currentMousePosition
                let initialFrame = self.dragStartWindowID == window.cgWindowID ? self.dragStartWindowFrame : nil
                log.debug("Adjacent resize: fallback tracker for \(window.cgWindowID) at \(cursor)")
                self.adjacentResizeTracker = AdjacentResizeTracker(
                    window: window,
                    cursor: cursor,
                    stashedIDs: StashManager.shared.stashedWindowIDs,
                    initialFrame: initialFrame
                )
            }

            log.info("Determined window being dragged: \(window)")
        }
    }

    private func resetDragState() {
        resizeContext = nil
        dragStartCursor = nil
        dragStartWindowID = nil
        dragStartWindowFrame = nil
        adjacentResizeTracker?.stopResync()
        adjacentResizeTracker = nil
        didFailToResolveDraggedWindow = false
        initialWindowFrame = nil
        determineDraggedWindowTask?.cancel()
        determineDraggedWindowTask = nil
    }

    private func hasWindowMoved(_ windowFrame: CGRect, _ initialFrame: CGRect) -> Bool {
        !initialFrame.topLeftPoint.approximatelyEqual(to: windowFrame.topLeftPoint) &&
            !initialFrame.topRightPoint.approximatelyEqual(to: windowFrame.topRightPoint) &&
            !initialFrame.bottomLeftPoint.approximatelyEqual(to: windowFrame.bottomLeftPoint) &&
            !initialFrame.bottomRightPoint.approximatelyEqual(to: windowFrame.bottomRightPoint)
    }

    private func hasWindowResized(_ windowFrame: CGRect, _ initialFrame: CGRect) -> Bool {
        !initialFrame.topLeftPoint.approximatelyEqual(to: windowFrame.topLeftPoint) ||
            !initialFrame.topRightPoint.approximatelyEqual(to: windowFrame.topRightPoint) ||
            !initialFrame.bottomLeftPoint.approximatelyEqual(to: windowFrame.bottomLeftPoint) ||
            !initialFrame.bottomRightPoint.approximatelyEqual(to: windowFrame.bottomRightPoint)
    }

    private func restoreInitialWindowSize(_ window: Window) async {
        let startFrame = window.frame

        guard let initialFrame = await WindowRecords.shared.getInitialFrame(for: window) else {
            return
        }

        if let screen = NSScreen.screenWithMouse {
            var newWindowFrame = window.frame
            newWindowFrame.size = initialFrame.size
            newWindowFrame = newWindowFrame.pushInside(screen.displayBounds)
            await window.setFrame(newWindowFrame)
        } else {
            window.performFrameAdjustment { writer in
                writer.setSize(initialFrame.size)
            }
        }

        // If the window doesn't contain the cursor, keep the original maxX
        if !window.frame.contains(currentMousePosition) {
            var newFrame = window.frame

            newFrame.origin.x = startFrame.maxX - newFrame.width
            await window.setFrame(newFrame)

            // If it still doesn't contain the cursor, move the window to be centered with the cursor
            if !newFrame.contains(currentMousePosition) {
                newFrame.origin.x = currentMousePosition.x - (newFrame.width / 2)
                await window.setFrame(newFrame)
            }
        }

        await WindowRecords.shared.eraseRecords(for: window)
    }

    private func processSnapAction() {
        guard let screen = NSScreen.screenWithMouse else {
            return
        }

        let mainScreen = NSScreen.screens[0]
        let screenFrame = screen.frame.flipY(screen: mainScreen)

        let inset = Defaults[.snapThreshold]
        let topInset = max(screen.menubarHeight / 2, inset)
        var ignoredFrame = screenFrame

        ignoredFrame.origin.x += inset
        ignoredFrame.size.width -= inset * 2
        ignoredFrame.origin.y += topInset
        ignoredFrame.size.height -= inset + topInset

        let oldDirection = resizeContext?.action.direction ?? .noAction

        if !ignoredFrame.contains(currentMousePosition) {
            let newDirection = WindowDirection.getSnapDirection(
                mouseLocation: currentMousePosition,
                currentDirection: oldDirection,
                screenFrame: screenFrame,
                ignoredFrame: ignoredFrame
            )

            // Only update if direction actually changed
            if newDirection != oldDirection {
                // Refresh accent colors in case user has enabled the wallpaper processor
                Task {
                    await AccentColorController.shared.refresh()
                }

                log.info("Window snapping direction changed: \(newDirection.debugDescription)")

                resizeContext?.setScreen(to: screen)
                resizeContext?.setAction(to: .init(newDirection), parent: nil)

                if let context = resizeContext {
                    previewController.open(context: context)
                }

                // Haptic feedback
                if newDirection != .noAction, Defaults[.hapticFeedback] {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
            }
        } else if !oldDirection.isNoOp {
            // Only close if we were showing something
            resizeContext?.setAction(to: .init(.noAction), parent: nil)
            previewController.close()
        }
    }
}
