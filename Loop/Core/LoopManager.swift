//
//  LoopManager.swift
//  Loop
//
//  Created by Kai Azim on 2023-08-15.
//

import Defaults
import os
import Scribe
import SwiftUI

@Loggable
@MainActor
final class LoopManager {
    static let shared = LoopManager()
    private init() {}

    /// Context for the current resize operation, tracking frame and edge adjustment state.
    /// Initialized when Loop opens with a target window and screen.
    private(set) var resizeContext: ResizeContext = .init()

    private let indicatorService = WindowActionIndicatorService()
    private let updater = Updater.shared

    private var accessibilityCheckerTask: Task<(), Never>?
    private var gestureToggleTask: Task<(), Never>?

    /// Opening prepares resizeContext asynchronously. We track that setup separately
    /// so rapid trigger events cannot act on the previous/default context.
    private struct Opening {
        let id = UUID()
        let window: Window?
        let openedByKeybind: Bool
        var action: WindowAction
        var reverseCycleWithShift: Bool?
        var didAcceptKeybind: Bool
        var closeAfterOpening = false
        var cancelled = false
    }

    private enum KeybindOpeningState {
        case idle, accepted, closing
    }

    private let keybindOpeningStateMirror = OSAllocatedUnfairLock(initialState: KeybindOpeningState.idle)
    private let keybindSessionIDMirror = OSAllocatedUnfairLock<UUID?>(initialState: nil)
    private var opening: Opening? {
        didSet {
            let status: KeybindOpeningState = if let opening, opening.didAcceptKeybind, !opening.cancelled {
                opening.closeAfterOpening ? .closing : .accepted
            } else {
                .idle
            }
            keybindOpeningStateMirror.withLock { $0 = status }

            if let opening {
                keybindSessionIDMirror.withLock { $0 = opening.openedByKeybind && !opening.cancelled ? opening.id : nil }
            } else if !isLoopActive {
                keybindSessionIDMirror.withLock { $0 = nil }
            }
        }
    }

    private var hideIndicatorOnNoSelection = false
    private var actionRevision: UInt64 = 0

    private(set) var isLoopActive: Bool = false {
        didSet {
            updateActiveWindowState()
            if !isLoopActive {
                keybindSessionIDMirror.withLock { $0 = nil }
            }
        }
    }

    private enum ActiveWindowState {
        case closed, withWindow, withoutWindow
    }

    private let activeWindowStateMirror = OSAllocatedUnfairLock(initialState: ActiveWindowState.closed)
    nonisolated var isLoopActiveAtomic: Bool {
        activeWindowStateMirror.withLock { $0 != .closed }
    }

    private func updateActiveWindowState() {
        let state: ActiveWindowState = if isLoopActive {
            resizeContext.window == nil ? .withoutWindow : .withWindow
        } else {
            .closed
        }
        activeWindowStateMirror.withLock { $0 = state }
    }

    private let hasParentCycleActionMirror = OSAllocatedUnfairLock<Bool>(initialState: false)
    nonisolated var hasParentCycleActionAtomic: Bool {
        hasParentCycleActionMirror.withLock { $0 }
    }

    private lazy var triggerKeyTimeoutTimer = TriggerKeyTimeoutTimer(
        closeCallback: { [weak self] forceClose in
            Task { await self?.closeLoop(forceClose: forceClose) }
        }
    )

    private(set) lazy var keybindTrigger = KeybindTrigger(
        openCallback: { [weak self] selection, request in
            Task {
                defer { request?.reject() }
                _ = try? await self?.openLoop(
                    startingAction: selection.action,
                    hideIndicatorOnNoSelection: Defaults[.hideOnNoSelectionForKeybinds],
                    reverseCycleWithShift: selection.reverseCycleWithShift,
                    openedByKeybind: true,
                    keybindOpenRequest: request
                )
            }
        },
        closeCallback: { [weak self] forceClose in
            Task {
                await self?.closeLoop(forceClose: forceClose)
            }
        },
        inputInterruptedCallback: { [weak self] in
            guard let sessionID = self?.keybindSessionIDMirror.withLock({ $0 }) else { return }
            Task { [weak self] in
                guard let self, keybindSessionIDMirror.withLock({ $0 == sessionID }) else { return }
                await closeLoop(forceClose: true)
            }
        },
        checkIfLoopOpen: { [weak self] in
            guard let self else { return false }
            return isLoopActiveAtomic && keybindOpeningStateMirror.withLock { $0 != .closing }
        },
        checkIfLoopHasNoWindow: { [weak self] in
            self?.activeWindowStateMirror.withLock { $0 == .withoutWindow } ?? false
        },
        checkIfOpeningFromKeybind: { [weak self] in
            self?.keybindOpeningStateMirror.withLock { $0 != .idle } ?? false
        }
    )

    private(set) lazy var middleClickTrigger = MiddleClickTrigger(
        openCallback: { [weak self] action in
            Task {
                try? await self?.openLoop(
                    startingAction: action,
                    hideIndicatorOnNoSelection: Defaults[.hideOnNoSelectionForKeybinds]
                )
            }
        },
        closeCallback: { [weak self] forceClose in
            Task {
                await self?.closeLoop(forceClose: forceClose)
            }
        },
        checkIfLoopOpen: { [weak self] in self?.isLoopActiveAtomic ?? false }
    )

    private(set) lazy var multitouchTrigger = MultitouchTrigger(
        openCallback: { [weak self] action, target in
            guard let self else { return .cancelled }
            return try await openLoop(
                startingAction: action,
                target: target,
                hideIndicatorOnNoSelection: Defaults[.hideOnNoSelectionForGestures]
            )
        },
        closeCallback: { [weak self] forceClose in
            Task {
                await self?.closeLoop(forceClose: forceClose)
            }
        },
        changeAction: { [weak self] action, reverse, canAdvanceCycle in
            Task {
                await self?.changeAction(
                    action,
                    canAdvanceCycle: canAdvanceCycle,
                    resumeCycleProgress: true,
                    reverse: reverse
                )
            }
        },
        checkIfLoopOpen: { [weak self] in
            self?.isLoopActive ?? false
        },
        canSelectWithoutWindow: { Self.canSelectWithoutWindow($0) }
    )

    private(set) lazy var mouseInteractionObserver = MouseInteractionObserver(
        changeAction: { [weak self] newAction in
            Task {
                // If the mouse moved, that means that the keybind trigger should no longer passthrough special events such as the emoji key.
                self?.keybindTrigger.canPassthroughNextSpecialEvent = false
                await self?.changeAction(newAction, canAdvanceCycle: false)
            }
        },
        advanceSelectedAction: { [weak self] selectedAction in
            Task {
                guard let self else { return }

                if let selectedAction, selectedAction.id != self.resizeContext.action.id {
                    return
                }

                if let selectedAction {
                    await self.changeAction(
                        selectedAction,
                        disableHapticFeedback: true,
                        canAdvanceCycle: false
                    )
                } else if let parent = self.resizeContext.parentAction {
                    await self.changeAction(
                        parent,
                        disableHapticFeedback: true,
                        canAdvanceCycle: true
                    )
                }
            }
        },
        canSelectNextCycleitem: { [weak self] in
            self?.hasParentCycleActionAtomic ?? false
        },
        checkIfLoopOpen: { [weak self] in self?.isLoopActiveAtomic ?? false }
    )

    func start() {
        accessibilityCheckerTask = Task(priority: .userInitiated) { [weak self] in
            for await status in AccessibilityManager.shared.stream(initial: true) {
                guard let self, !Task.isCancelled else {
                    return
                }

                if status {
                    await keybindTrigger.start()
                    middleClickTrigger.start()
                    if Defaults[.enableGestures] {
                        multitouchTrigger.start()
                    }
                } else {
                    keybindTrigger.stop()
                    middleClickTrigger.stop()
                    multitouchTrigger.stop()
                }
            }
        }

        gestureToggleTask = Task(priority: .userInitiated) { [weak self] in
            for await enabled in Defaults.updates(.enableGestures, initial: false) {
                guard let self, !Task.isCancelled else { break }

                if enabled, AccessibilityManager.shared.isGranted {
                    multitouchTrigger.start()
                } else {
                    multitouchTrigger.stop()
                }
            }
        }
    }

    func shutdown() {
        actionRevision += 1

        accessibilityCheckerTask?.cancel()
        accessibilityCheckerTask = nil
        gestureToggleTask?.cancel()
        gestureToggleTask = nil

        indicatorService.closeAll()

        keybindTrigger.stop()
        middleClickTrigger.stop()
        mouseInteractionObserver.stop()
        multitouchTrigger.shutdown()
        triggerKeyTimeoutTimer.cancel()

        opening = nil
        isLoopActive = false
        hasParentCycleActionMirror.withLock { $0 = false }
    }
}

enum LoopManagerError: LocalizedError {
    case accessibilityNotGranted
    case appExcluded
    case fullscreenWindow
    case missionControlShowing

    var errorDescription: String? {
        switch self {
        case .accessibilityNotGranted:
            "Cannot open Loop: accessibility permission not granted"
        case .appExcluded:
            "Cannot open Loop: app is excluded"
        case .fullscreenWindow:
            "Cannot open Loop: target window is fullscreen"
        case .missionControlShowing:
            "Cannot open Loop: Mission Control or App Exposé is showing"
        }
    }
}

enum LoopOpenResult {
    case opened
    case alreadyOpening
    case alreadyOpen
    case cancelled
}

// MARK: - Opening/Closing Loop

extension LoopManager {
    private func openLoop(
        startingAction: WindowAction,
        target: TargetWindow = .fallback,
        hideIndicatorOnNoSelection: Bool,
        reverseCycleWithShift: Bool? = nil,
        openedByKeybind: Bool = false,
        keybindOpenRequest: KeybindOpenRequest? = nil
    ) async throws -> LoopOpenResult {
        if opening?.closeAfterOpening == true { return .cancelled }

        guard AccessibilityManager.shared.isGranted else {
            throw LoopManagerError.accessibilityNotGranted
        }

        guard !MissionControl.isShowing else {
            throw LoopManagerError.missionControlShowing
        }

        if var opening, !isLoopActive {
            guard !opening.cancelled,
                  keybindOpenRequest == nil || opening.window != nil || Self.canSelectWithoutWindow(startingAction)
            else { return .cancelled }

            if startingAction.direction != .noSelection {
                opening.action = startingAction
                opening.reverseCycleWithShift = reverseCycleWithShift
            }
            setOpening(opening, accepting: keybindOpenRequest)
            return .alreadyOpening
        }

        guard !isLoopActive else {
            // Without a window, the radial menu still switches to the action and warns if it needs one
            _ = keybindOpenRequest?.accept()
            // If using Karabiner-Elements, TriggerKeybindObserver may call openLoop twice, as key events arrive in quick succession.
            // This happens because Karabiner-Elements sends modifier keys and other keys as separate, rapid events.
            // As a result, Loop might be opened before the full keybind is pressed.
            // In these cases, we can simply update the action instead of reopening the Loop.
            if startingAction.direction != .noSelection { // Can switch to .noAction still!
                await changeAction(startingAction, disableHapticFeedback: true, reverseCycleWithShift: reverseCycleWithShift)
            }

            return .alreadyOpen
        }

        let window: Window? = switch target {
        case .fallback: WindowUtility.userDefinedTargetWindow()
        case let .window(window): window
        case .noWindow: nil
        }

        let rejection = WindowUtility.rejection(for: window)
        var resolvedStartingAction = startingAction
        if startingAction.direction == .cycle, rejection != nil {
            let context = ResizeContext(window: window)
            await context.refreshResolvedState()
            resolvedStartingAction = proposeCycleAction(
                startingAction,
                canAdvance: true,
                resumeProgress: false,
                reverse: false,
                reverseCycleWithShift: reverseCycleWithShift,
                context: context
            )?.action ?? startingAction
        }

        switch resolvedStartingAction.direction.switchesDesktop ? nil : rejection {
        case .appExcluded: throw LoopManagerError.appExcluded
        case .fullscreenWindow: throw LoopManagerError.fullscreenWindow
        case nil: break
        }

        if keybindOpenRequest != nil, window == nil, !Self.canSelectWithoutWindow(startingAction) { return .cancelled }
        let newOpening = Opening(
            window: window,
            openedByKeybind: openedByKeybind,
            action: startingAction,
            reverseCycleWithShift: reverseCycleWithShift,
            didAcceptKeybind: false
        )
        setOpening(newOpening, accepting: keybindOpenRequest)

        actionRevision += 1
        self.hideIndicatorOnNoSelection = hideIndicatorOnNoSelection
        hasParentCycleActionMirror.withLock { $0 = false }

        defer {
            if opening?.id == newOpening.id { opening = nil }
        }

        log.info("Opening Loop with starting action: \(startingAction) and target window: \(window?.description ?? "(none)")")

        // Refresh accent colors in case user has enabled the wallpaper processor
        Task {
            await AccentColorController.shared.refresh()
        }

        let initialFrame: CGRect = if let window {
            // In case of a stashed window, use the revealed frame instead to prevent issue with frame calculation later.
            await StashManager.shared.getRevealedFrameForStashedWindow(
                id: window.cgWindowID
            ) ?? window.frame
        } else {
            .zero
        }

        let preparedContext = ResizeContext(
            window: window,
            initialFrame: initialFrame,
            initialMousePosition: NSEvent.mouseLocation
        )
        await preparedContext.refreshResolvedState()

        guard let currentOpening = opening, currentOpening.id == newOpening.id, !currentOpening.cancelled else {
            return .cancelled
        }
        resizeContext = preparedContext

        if !Defaults[.disableCursorInteraction] {
            mouseInteractionObserver.start(initialMousePosition: resizeContext.initialMousePosition)
        }

        isLoopActive = true
        indicatorService.openAndUpdate(context: resizeContext, hideOnNoSelection: hideIndicatorOnNoSelection)

        await changeAction(
            currentOpening.action,
            disableHapticFeedback: true,
            reverseCycleWithShift: currentOpening.reverseCycleWithShift
        )

        guard let completed = opening, completed.id == newOpening.id, !completed.cancelled else { return .cancelled }
        opening = nil
        if completed.closeAfterOpening {
            await closeLoop(forceClose: false)
        } else {
            triggerKeyTimeoutTimer.start()
        }
        return .opened
    }

    private func setOpening(_ opening: Opening, accepting request: KeybindOpenRequest?) {
        var accepted = opening
        accepted.didAcceptKeybind = true

        // The event tap must see the opening before it can handle the matching key-up.
        // Once it stops waiting, the key has reached the app, but its action still runs
        guard let request, request.accept(beforeSignaling: { self.opening = accepted }) else {
            self.opening = opening
            return
        }
    }

    static func canSelectWithoutWindow(_ action: WindowAction) -> Bool {
        // A fresh cycle starts at its first step, even when advancing backward.
        guard let action = action.direction == .cycle ? action.cycleActions?.first : action else { return false }
        if action.direction == .stash, let screen = ScreenUtility.screen(for: action, window: nil) {
            return StashManager.shared.stashedWindow(for: action, on: screen) != nil
        }
        // No selection needs no window to show, but there's nothing to run without one
        return !action.direction.isNoOp && !action.direction.needsWindow
    }

    private func closeLoop(forceClose: Bool) async {
        if forceClose {
            actionRevision += 1
        }

        if var opening {
            if opening.didAcceptKeybind, !forceClose {
                opening.closeAfterOpening = true
                self.opening = opening
                return
            }
            opening.cancelled = true
            self.opening = opening
        }

        guard isLoopActive == true else { return }
        log.info("Closing Loop (force closed: \(forceClose))")

        indicatorService.closeAll()
        isLoopActive = false
        hasParentCycleActionMirror.withLock { $0 = false }

        triggerKeyTimeoutTimer.cancel()
        mouseInteractionObserver.stop()

        // Handle normal actions with a target window
        if !forceClose {
            // If the preview was disabled, the window will already be in the specified action's frame.
            // So only resize the window if the preview is enabled.
            if Defaults[.previewVisibility],
               !resizeContext.action.direction.willFocusWindow {
                Task {
                    _ = try? await WindowActionEngine.shared.apply(context: resizeContext)
                }
            }

            // Icon stuff
            Defaults[.timesLooped] += 1
            IconManager.checkIfUnlockedNewIcon()
        }

        Task {
            if updater.shouldAutoPresentUpdateWindow {
                await updater.showUpdateWindowIfEligible()
            }
        }
    }
}

// MARK: - Changing Actions

extension LoopManager {
    /// Changes the action to the provided one, or the next cycle action if available.
    /// - Parameters:
    ///   - newAction: The action to change to. If a cycle is provided, Loop will use the current action as context to choose an appropriate next action.
    ///   - triggeredFromScreenChange: If this action was triggered from a screen change, this will prevent cycle keybinds from infinitely changing screens.
    ///   - disableHapticFeedback: This will prevent haptic feedback.
    ///   - canAdvanceCycle: This will prevent the cycle from advancing if set to false. This is currently used when changing actions via the radial menu.
    ///   - resumeCycleProgress: When the cycle can't advance, resumes its stored progress instead of restarting it. Used by gestures.
    ///   - reverse: Steps a cycle backwards, or performs the opposite of any other action, such as smaller for larger.
    private func changeAction(
        _ newAction: WindowAction,
        triggeredFromScreenChange: Bool = false,
        disableHapticFeedback: Bool = false,
        canAdvanceCycle: Bool = true,
        resumeCycleProgress: Bool = false,
        reverse: Bool = false,
        reverseCycleWithShift: Bool? = nil
    ) async {
        var newAction = newAction
        if reverse, newAction.direction != .cycle {
            guard let opposite = newAction.direction.opposite else { return }
            newAction = WindowAction(opposite)
        }

        let originatingContext = resizeContext

        guard isLoopActive else {
            return
        }

        let incomingAllowsRepeatedSelection = newAction.allowsRepeatedSelection

        // Before choosing a screen, so the "no selection" Loop opens with doesn't choose it for the first real action.
        // Screen switching actions start from the window's screen, which only the first real action can pick.
        guard originatingContext.action.id != newAction.id || incomingAllowsRepeatedSelection else {
            return
        }

        guard let currentScreen = originatingContext.screen ?? resolveAndStoreTargetScreen(
            action: newAction,
            window: originatingContext.window
        ) else {
            return
        }

        actionRevision += 1
        let originatingRevision = actionRevision

        var newParentAction: WindowAction? = nil
        var cycleProposal: CycleActionCoordinator.Proposal?

        triggerKeyTimeoutTimer.cancel()
        triggerKeyTimeoutTimer.start()

        if newAction.direction == .cycle {
            newParentAction = newAction
            cycleProposal = proposeCycleAction(
                newAction,
                canAdvance: canAdvanceCycle,
                resumeProgress: resumeCycleProgress,
                reverse: reverse,
                reverseCycleWithShift: reverseCycleWithShift
            )
            if let cycleProposal {
                newAction = cycleProposal.action
            } else if !canAdvanceCycle {
                newAction = .init(.noAction)
            }

            guard newAction.direction.isNoOp || newAction.direction.switchesDesktop || WindowUtility.rejection(for: originatingContext.window) == nil else { return }

            // Prevents an endless loop of cycling screens. example: when a cycle only consists of:
            // 1. next screen
            // 2. previous screen
            if triggeredFromScreenChange, newAction.direction.willChangeScreen {
                performHapticFeedback()
                return
            }

            // Commit before the screen or target changes, even if the child is already current
            if let cycleProposal, let newParentAction {
                guard let committedAction = resizeContext.commitCycleAction(
                    cycleProposal,
                    in: newParentAction
                ) else {
                    return
                }

                newAction = committedAction
            }

            if cycleProposal != nil,
               newAction == resizeContext.action,
               !canAdvanceCycle || (
                   !newAction.direction.willChangeScreen &&
                       !newAction.allowsRepeatedSelection
               ),
               let newParentAction {
                if resizeContext.parentAction != newParentAction {
                    setResizeAction(to: resizeContext.action, parent: newParentAction)
                }
                return
            }
        } else {
            guard newAction.direction.isNoOp || newAction.direction.switchesDesktop || WindowUtility.rejection(for: originatingContext.window) == nil else { return }
            // By removing the parent cycle action, a left click will not advance the user's previously set cycle.
            newParentAction = nil
        }

        if let stashedWindow = StashManager.shared.stashedWindow(for: newAction, on: currentScreen) {
            let preparedTarget = await ResizeContext.prepareWindowTarget(stashedWindow.window)

            guard resizeContext === originatingContext,
                  actionRevision == originatingRevision
            else {
                return
            }

            originatingContext.commitWindowTarget(preparedTarget)
            updateActiveWindowState()
        }

        if newAction.direction.willChangeScreen {
            let newScreen = ScreenUtility.targetScreen(for: newAction.direction, from: currentScreen) ?? currentScreen

            // If the current action is either `.noAction`/`.noSelection`, or `.smaller`/`.larger` etc,
            // then we will preserve the window's proportional frame relative to the current screen on the new screen.
            if resizeContext.action.direction.isNoOp || resizeContext.action.willManipulateExistingWindowFrame {
                if let targetWindow = resizeContext.window {
                    await setResizeAction(to: ScreenUtility.actionAfterScreenSwitch(for: targetWindow, from: currentScreen), parent: nil)
                } else {
                    setResizeAction(to: .init(.center), parent: nil)
                }
            }

            resizeContext.setScreen(to: newScreen)
            indicatorService.openAndUpdate(context: resizeContext, hideOnNoSelection: hideIndicatorOnNoSelection)

            if let parent = newParentAction {
                setResizeAction(to: newAction, parent: newParentAction)
                await changeAction(parent, triggeredFromScreenChange: true, reverseCycleWithShift: reverseCycleWithShift)
            } else if !Defaults[.previewVisibility] {
                if !disableHapticFeedback {
                    performHapticFeedback()
                }

                Task {
                    _ = try? await WindowActionEngine.shared.apply(context: resizeContext)
                }
            }

            log.info("Screen changed: \(newScreen.localizedName)")

            return
        }

        if newAction != resizeContext.action || newAction.allowsRepeatedSelection {
            if !disableHapticFeedback {
                performHapticFeedback()
            }

            let previousActionWasNoOp = resizeContext.action.direction.isNoOp
            setResizeAction(to: newAction, parent: newParentAction)
            if !Defaults[.previewVisibility], !previousActionWasNoOp {
                await resizeContext.refreshResolvedState()
            }
            indicatorService.openAndUpdate(context: resizeContext, hideOnNoSelection: hideIndicatorOnNoSelection)

            Task { [weak self, originatingContext] in
                // If the action is to focus a window in a specific direction, find and activate that window
                // This can work even without a current window (navigates from screen center)
                if newAction.direction.willFocusWindow {
                    if let newTargetWindow = await WindowActionEngine.shared.resolveFocusTarget(
                        newAction,
                        currentWindow: originatingContext.window
                    ) {
                        let preparedTarget = await ResizeContext.prepareWindowTarget(newTargetWindow)

                        guard let self,
                              resizeContext === originatingContext,
                              actionRevision == originatingRevision
                        else {
                            return
                        }

                        originatingContext.commitWindowTarget(preparedTarget)
                        updateActiveWindowState()
                        log.info("Focusing window: \(newTargetWindow)")
                        await newTargetWindow.focus()
                    }
                } else if !Defaults[.previewVisibility] {
                    _ = try? await WindowActionEngine.shared.apply(context: originatingContext)
                }
            }

            log.info("Window action changed: \(newAction)")
        }
    }

    private func proposeCycleAction(
        _ action: WindowAction,
        canAdvance: Bool,
        resumeProgress: Bool,
        reverse: Bool,
        reverseCycleWithShift: Bool? = nil,
        context: ResizeContext? = nil
    ) -> CycleActionCoordinator.Proposal? {
        // Allow cycling backwards only if:
        // - Shift is not part of the action's keybind
        // - Shift is not part of the trigger key
        // - The user has enabled the setting
        let allowReverseCycle = action.direction == .cycle
            && !WindowActionCache.shared.keys(for: action).contains(.kVK_Shift)
            && Defaults[.triggerKey].baseModifiers.contains(.kVK_Shift) == false
            && Defaults[.cycleBackwardsOnShiftPressed]

        let mode: CycleActionCoordinator.SelectionMode = if canAdvance {
            reverse || (reverseCycleWithShift ?? (allowReverseCycle && keybindTrigger.effectiveEventFlags.contains(.maskShift)))
                ? .advance(.backward)
                : .advance(.forward)
        } else if resumeProgress {
            .resumeCurrent
        } else {
            .selectCurrent
        }

        return (context ?? resizeContext).proposeCycleAction(
            in: action,
            restartAtBeginningWhenInterrupted: Defaults[.cycleModeRestartEnabled],
            mode: mode
        )
    }

    private func performHapticFeedback() {
        if Defaults[.hapticFeedback] {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }

    private func setResizeAction(to newAction: WindowAction, parent newParentAction: WindowAction?) {
        resizeContext.setAction(to: newAction, parent: newParentAction)
        hasParentCycleActionMirror.withLock { $0 = newParentAction != nil }
    }

    private func resolveAndStoreTargetScreen(action: WindowAction, window: Window?) -> NSScreen? {
        let targetScreen = ScreenUtility.screen(for: action, window: window)

        resizeContext.setScreen(to: targetScreen)

        if !resizeContext.action.direction.isNoOp {
            // If a screen was previously not selected, then the preview needs to be opened.
            indicatorService.openAndUpdate(context: resizeContext, hideOnNoSelection: hideIndicatorOnNoSelection)
        }

        return targetScreen
    }
}
