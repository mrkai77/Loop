//
//  InitialWindowFrameManager.swift
//  Loop
//

import Defaults
import SwiftUI

@MainActor
final class InitialWindowFrameManager {
    static let shared = InitialWindowFrameManager()

    @MainActor
    private final class Observation {
        let observer: AXObserver
        let application: AXUIElement
        let action: WindowAction.SemanticKey
        var tracker: InitialWindowFrames.WindowTracker
        var pending: [UUID: Task<(), Never>] = [:]
        private var launchWindows: [CGWindowID: AXUIElement] = [:]
        private var tabGroups: [CGWindowID: AXUIElement] = [:]
        private var launchTimeout: Task<(), Never>?

        init(
            observer: AXObserver,
            application: AXUIElement,
            action: WindowAction.SemanticKey,
            start: InitialWindowFrames.ObservationStart,
            listed: [CGWindowID: AXUIElement]
        ) {
            self.observer = observer
            self.application = application
            self.action = action
            self.tracker = InitialWindowFrames.WindowTracker(start: start, listed: Set(listed.keys))
            if tracker.isRestoring {
                self.launchWindows = listed
            }
        }

        /// Start the grace period at the first eligible window, so a slow splash
        /// screen cannot use up the time allotted to restore document groups.
        func scheduleLaunchEnd() {
            guard tracker.isRestoring, launchTimeout == nil else { return }
            launchTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                self?.tracker.finishLaunch()
                self?.launchWindows.removeAll()
                self?.tabGroups.removeAll()
            }
        }

        /// The native tab bar follows the selected window, even when switching
        /// back to an old tab produces no window-created notification.
        func hasMultipleTabs(_ window: Window) throws -> Bool {
            guard let group = try InitialWindowFrames.windowTabGroup(window.axWindow) else { return false }
            if tracker.isRestoring {
                tabGroups[window.cgWindowID] = group
            }
            return true
        }

        func captureLaunchWindows(_ listed: [CGWindowID: AXUIElement]) {
            guard tracker.isRestoring else { return }
            let captured = tracker.captureLaunchWindows(Set(listed.keys)) { [launchWindows, tabGroups] id in
                if let group = tabGroups[id], let selected = try? group.getWindowID(), selected != id {
                    return .switchedTo(selected)
                }

                // A background tab remains valid. Only an invalid AX element
                // confirms closure, so treat timeouts as inconclusive.
                guard let window = launchWindows[id] else { return .unknown }
                AXUIElementSetMessagingTimeout(window, 0.1)
                var settable = DarwinBoolean(false)
                let result = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable)
                return result == .invalidUIElement ? .closed : .unknown
            }
            if captured {
                launchWindows = listed
            }
        }
    }

    private var observations: [pid_t: Observation] = [:]
    private var registrations: [pid_t: (token: UUID, action: WindowAction.SemanticKey, task: Task<(), Never>)] = [:]
    private var subscriptions: [Task<(), Never>] = []
    private var workspaceObservers: [NSObjectProtocol] = []

    private init() {}

    func start() {
        guard subscriptions.isEmpty else {
            return
        }
        let frames = Defaults.updates(.initialWindowFrames, initial: false)
        let exclusions = Defaults.updates(.excludedApps, initial: false)
        let permission = AccessibilityManager.shared.stream(initial: false)
        subscriptions = [
            Task {
                for await _ in frames {
                    reconcileObservations()
                }
            },
            Task {
                for await _ in exclusions {
                    reconcileObservations()
                }
            },
            Task {
                for await _ in permission {
                    reconcileObservations()
                }
            }
        ]
        let center = NSWorkspace.shared.notificationCenter
        let launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            MainActor.assumeIsolated {
                self?.register(app, start: .launch)
            }
        }
        workspaceObservers.append(launchObserver)
        let terminationObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            MainActor.assumeIsolated {
                self?.remove(app.processIdentifier)
            }
        }
        workspaceObservers.append(terminationObserver)
        reconcileObservations()
    }

    func shutdown() {
        subscriptions.forEach { $0.cancel() }
        subscriptions.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        for pid in Set(observations.keys).union(registrations.keys) {
            remove(pid)
        }
    }

    private func action(for app: NSRunningApplication) -> WindowAction.SemanticKey? {
        guard !subscriptions.isEmpty,
              AccessibilityManager.shared.isGranted,
              !app.isTerminated,
              app.activationPolicy == .regular
        else {
            return nil
        }
        return InitialWindowFrames.action(for: app)?.semanticKey
    }

    /// Reconcile both installed observers and apps still waiting for AX to start.
    /// Taking a new baseline for an unchanged app would swallow pending windows.
    private func reconcileObservations() {
        guard !Task.isCancelled, !subscriptions.isEmpty else {
            return
        }
        let apps = NSWorkspace.shared.runningApplications
        var desired: [pid_t: WindowAction.SemanticKey] = [:]
        for app in apps {
            desired[app.processIdentifier] = action(for: app)
        }
        var current = observations.mapValues(\.action)
        for (pid, registration) in registrations {
            current[pid] = registration.action
        }
        let changes = InitialWindowFrames.observationChanges(from: current, to: desired)
        for pid in changes.remove {
            remove(pid)
        }
        guard !changes.add.isEmpty,
              let snapshot = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
        else {
            return
        }
        let existing = InitialWindowFrames.windowIDsByPID(in: snapshot)
        for app in apps where changes.add.contains(app.processIdentifier) {
            register(app, start: .running(existing: existing[app.processIdentifier] ?? []))
        }
    }

    private func remove(_ pid: pid_t) {
        registrations.removeValue(forKey: pid)?.task.cancel()
        guard let observation = observations.removeValue(forKey: pid) else {
            return
        }
        observation.pending.values.forEach { $0.cancel() }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observation.observer), .commonModes)
    }

    private func register(_ app: NSRunningApplication, start: InitialWindowFrames.ObservationStart) {
        let pid = app.processIdentifier
        guard let configured = action(for: app),
              observations[pid] == nil,
              registrations[pid] == nil
        else {
            return
        }
        let token = UUID()
        let task = Task {
            defer {
                // A settings change may already have registered a replacement for this PID.
                if registrations[pid]?.token == token {
                    registrations[pid] = nil
                }
            }
            // AX may not be ready when the workspace reports an application launch.
            for delay in [Duration.zero, .milliseconds(200), .milliseconds(500), .seconds(1)] {
                do {
                    if delay > .zero {
                        try await Task.sleep(for: delay)
                    }
                } catch {
                    return
                }
                guard !Task.isCancelled, action(for: app) == configured else {
                    return
                }
                if install(app, action: configured, start: start) {
                    return
                }
            }
        }
        registrations[pid] = (token, configured, task)
    }

    /// AX can return elements before their IDs are readable. The tracker checks
    /// missing elements for closure before treating a new tab as a new group.
    private func listedWindows(_ windows: [AXUIElement]) -> [CGWindowID: AXUIElement] {
        var listed: [CGWindowID: AXUIElement] = [:]
        for window in windows {
            if let id = try? window.getWindowID(), id != kCGNullWindowID {
                listed[id] = window
            }
        }
        return listed
    }

    private func install(
        _ app: NSRunningApplication,
        action: WindowAction.SemanticKey,
        start: InitialWindowFrames.ObservationStart
    ) -> Bool {
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.1)
        var observer: AXObserver?
        let result = AXObserverCreate(pid, { observer, element, _, _ in
            MainActor.assumeIsolated {
                InitialWindowFrameManager.shared.receive(observer, element: element)
            }
        }, &observer)
        guard result == .success,
              let observer,
              AXObserverAddNotification(observer, application, kAXWindowCreatedNotification as CFString, nil) == .success
        else {
            return false
        }
        let windows: [AXUIElement]? = try? application.getValue(.windows)
        // A running app may have no AX windows while hidden. Its CG baseline is sufficient.
        if case .launch = start, windows == nil {
            AXObserverRemoveNotification(observer, application, kAXWindowCreatedNotification as CFString)
            return false
        }
        let observation = Observation(
            observer: observer,
            application: application,
            action: action,
            start: start,
            listed: listedWindows(windows ?? [])
        )
        observations[pid] = observation
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        if case .launch = start, let windows {
            for window in windows {
                created(window, app: app, observation: observation)
            }
        }
        return true
    }

    private func receive(_ observer: AXObserver, element: AXUIElement) {
        guard let (pid, observation) = observations.first(where: { CFEqual($0.value.observer, observer) }),
              let app = NSRunningApplication(processIdentifier: pid)
        else {
            return
        }
        created(element, app: app, observation: observation)
    }

    private func readableFrame(_ element: AXUIElement) -> CGRect? {
        guard let position: CGPoint = try? element.getValue(.position),
              let size: CGSize = try? element.getValue(.size),
              [position.x, position.y, size.width, size.height].allSatisfy(\.isFinite),
              size.width > 0,
              size.height > 0
        else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    /// Claim the window once, retry transient AX failures, and abandon placement
    /// if the user or app moved the window during a retry or the final AX reads.
    private func created(_ element: AXUIElement, app: NSRunningApplication, observation: Observation) {
        guard action(for: app) == observation.action else {
            return
        }
        AXUIElementSetMessagingTimeout(element, 0.1)
        var windowID: CGWindowID?
        var initialFrame = readableFrame(element)
        let pid = app.processIdentifier
        let token = UUID()
        observation.pending[token] = Task {
            defer {
                observation.pending[token] = nil
                if windowID != nil {
                    observation.tracker.finishLaunchIfUnresolved()
                }
            }
            _ = await InitialWindowFrames.waitUntilReady {
                guard observations[pid] === observation, action(for: app) == observation.action else {
                    return .skip
                }
                if windowID == nil {
                    guard let id = try? element.getWindowID(), id != kCGNullWindowID else {
                        return .wait
                    }
                    guard observation.tracker.claim(id) else {
                        return .skip
                    }
                    windowID = id
                }
                guard let windows: [AXUIElement] = try? observation.application.getValue(.windows) else {
                    return .wait
                }
                let listed = listedWindows(windows)
                observation.captureLaunchWindows(listed)
                guard let frame = readableFrame(element) else {
                    return .wait
                }
                if let initialFrame, initialFrame != frame {
                    return .skip
                }
                initialFrame = frame
                do {
                    guard let role: String = try element.getValue(.subrole),
                          let minimized: Bool = try element.getValue(.minimized)
                    else {
                        return .wait
                    }
                    let fullscreen: Bool = try element.getValue(.fullScreen) ?? false
                    guard role == NSAccessibility.Subrole.standardWindow.rawValue,
                          !minimized,
                          !fullscreen
                    else {
                        return .skip
                    }
                    // Window.isResizable returns true on AX errors; automatic placement must wait instead.
                    guard try element.canSetValue(.size),
                          let candidate = try? Window(element: element, pid: pid)
                    else {
                        return .wait
                    }
                    guard candidate.cgWindowID == windowID else {
                        return .skip
                    }
                    let hasMultipleTabs = try observation.hasMultipleTabs(candidate)
                    let readiness = observation.tracker.readiness(
                        for: candidate.cgWindowID,
                        isListed: listed[candidate.cgWindowID] != nil,
                        hasMultipleTabs: hasMultipleTabs
                    )
                    guard readiness == .ready else {
                        return readiness
                    }
                    guard readableFrame(element) == frame else {
                        return .skip
                    }
                    observation.scheduleLaunchEnd()
                    return place(candidate)
                } catch {
                    return .wait
                }
            }
        }
    }

    private func place(_ window: Window) -> InitialWindowFrames.Readiness {
        guard let screen = ScreenUtility.screenContaining(window),
              let (frame, bounds) = InitialWindowFrames.frame(for: window, on: screen)
        else {
            return .skip
        }
        window.setFrameSynchronously(frame)
        guard let applied = readableFrame(window.axWindow) else {
            return .skip
        }
        _ = WindowEngine.handleSizeConstrainedWindow(
            window: window,
            actualFrame: applied,
            targetFrame: frame,
            bounds: bounds,
            resolvedProperties: nil
        )
        return .ready
    }
}
