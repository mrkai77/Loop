//
//  InitialWindowFrames.swift
//  Loop
//

import AppKit
import Defaults

enum InitialWindowFrames {
    static func allowsPlacement(bundleID: String, url: URL) -> Bool {
        bundleID != Bundle.main.bundleIdentifier && !Defaults[.excludedApps].contains(url)
    }

    /// Placement needs a complete target frame. Fullscreen uses a separate macOS action.
    static func supports(_ direction: WindowDirection) -> Bool {
        direction == .custom || (direction.frameMultiplyValues != nil && direction != .fullscreen)
    }

    /// Preserve Size and Initial Size depend on the current window or its history.
    static func supports(_ action: WindowAction) -> Bool {
        supports(action.direction) && (action.direction != .custom || action.sizeMode == .custom)
    }

    /// Returns an app's configured initial frame action without changing any windows.
    static func action(for app: NSRunningApplication) -> WindowAction? {
        guard let id = app.bundleIdentifier,
              let url = app.bundleURL,
              allowsPlacement(bundleID: id, url: url),
              let action = Defaults[.initialWindowFrames][id],
              supports(action)
        else {
            return nil
        }
        return action
    }

    /// Calculates the configured frame on the supplied display without resizing the window.
    /// Uses actual window properties so pixel dimensions are not scaled as an editor preview.
    static func frame(for window: Window, on screen: NSScreen) -> (frame: CGRect, bounds: CGRect)? {
        guard let app = window.nsRunningApplication, let action = action(for: app) else {
            return nil
        }
        let properties = Window.ResolvedProperties(from: window)
        let context = ResizeContext(window: window, initialFrame: properties.frame, screen: screen, action: action)
        context.resolvedWindowProperties = properties
        guard let frame = placementFrame(in: context) else {
            return nil
        }
        return (frame, context.paddedBounds)
    }

    /// Use the same padded target as an action invoked by a keybind.
    static func placementFrame(in context: ResizeContext) -> CGRect? {
        let target = context.getTargetFrame()
        // The resolver also returns zero for invalid geometry. Only forward an explicitly requested zero.
        guard target.raw.size.width > 0 || context.action.width == 0,
              target.raw.size.height > 0 || context.action.height == 0
        else {
            return nil
        }
        return constrain(target.padded, to: context.paddedBounds)
    }

    /// Keep the requested frame within the display's usable area.
    static func constrain(_ frame: CGRect, to bounds: CGRect) -> CGRect? {
        guard frame.isFinite,
              bounds.isFinite,
              frame.size.width >= 0,
              frame.size.height >= 0,
              bounds.size.width > 0,
              bounds.size.height > 0
        else {
            return nil
        }
        var result = frame
        result.size = CGSize(width: min(frame.width, bounds.width), height: min(frame.height, bounds.height))
        return result.pushInside(bounds)
    }

    enum Readiness {
        case wait
        case skip
        case ready
    }

    /// AX can omit hidden windows, windows on other Spaces and unselected native tabs.
    static func windowIDsByPID(in windows: [[String: Any]]) -> [pid_t: Set<CGWindowID>] {
        var result: [pid_t: Set<CGWindowID>] = [:]
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let id = window[kCGWindowNumber as String] as? CGWindowID
            else {
                continue
            }
            result[pid, default: []].insert(id)
        }
        return result
    }

    enum ObservationStart {
        case launch
        case running(existing: Set<CGWindowID>)
    }

    /// Rebuild only observations whose effective action changed. This includes apps
    /// that became excluded or lost access, but leaves unrelated AX retries intact.
    static func observationChanges(
        from current: [pid_t: WindowAction.SemanticKey],
        to desired: [pid_t: WindowAction.SemanticKey]
    ) -> (remove: Set<pid_t>, add: Set<pid_t>) {
        let changed = Set(current.keys).union(desired.keys).filter { current[$0] != desired[$0] }
        return (changed.intersection(current.keys), changed.intersection(desired.keys))
    }

    /// AX lists the selected window of each native tab group. Restoring another
    /// group adds a window, whereas selecting a tab replaces a live window.
    struct WindowTracker {
        private var seen: Set<CGWindowID>
        private var launchIDs: Set<CGWindowID>
        private var lastListed: Set<CGWindowID>?

        var isRestoring: Bool { lastListed != nil }

        init(start: ObservationStart, listed: Set<CGWindowID>) {
            switch start {
            case .launch:
                self.seen = []
                self.launchIDs = listed
                self.lastListed = listed
            case let .running(existing):
                self.seen = existing.union(listed)
                self.launchIDs = []
                self.lastListed = nil
            }
        }

        /// Claim an ID before checking its frame. Skipped and timed-out windows must
        /// stay seen even if AX reports them again through a different element.
        mutating func claim(_ id: CGWindowID) -> Bool {
            id != kCGNullWindowID && seen.insert(id).inserted
        }

        enum MissingWindow {
            case closed
            case switchedTo(CGWindowID)
            case unknown
        }

        /// A closed splash window can disappear as documents open. A tab switch
        /// can also coincide with a restore, so exclude the replacement tab only.
        /// Returns whether the caller should retain the new AX snapshot.
        @discardableResult
        mutating func captureLaunchWindows(
            _ listed: Set<CGWindowID>,
            missingWindow: (CGWindowID) -> MissingWindow
        ) -> Bool {
            guard let lastListed, !listed.isEmpty else { return false }
            var restored = listed.subtracting(lastListed)
            for id in lastListed.subtracting(listed) {
                switch missingWindow(id) {
                case .closed:
                    continue
                case let .switchedTo(selected) where listed.contains(selected):
                    restored.remove(selected)
                default:
                    // AX may return a partial list before the new tab is visible.
                    // Keep the previous snapshot until a replacement appears.
                    guard !listed.isSubset(of: lastListed) else { return false }
                    restored.removeAll()
                }
            }
            launchIDs.formIntersection(listed)
            launchIDs.formUnion(restored)
            self.lastListed = listed
            return true
        }

        /// Windows already identified at launch can finish their readiness retries.
        mutating func finishLaunch() {
            lastListed = nil
        }

        /// An unlisted window that times out must not authorize a later tab.
        mutating func finishLaunchIfUnresolved() {
            if lastListed?.isEmpty == true {
                finishLaunch()
            }
        }

        func readiness(for id: CGWindowID, isListed: Bool, hasMultipleTabs: Bool) -> Readiness {
            // AX can announce a background tab first. Only the selected tab is listed.
            guard isListed else {
                return .wait
            }
            if hasMultipleTabs, !launchIDs.contains(id) {
                return .skip
            }
            return .ready
        }
    }

    /// Check direct window children only; do not search through app content.
    static func windowTabGroup(_ window: AXUIElement) throws -> AXUIElement? {
        let children: [AXUIElement] = try window.getValue(.children) ?? []
        for child in children {
            let error = AXUIElementSetMessagingTimeout(child, 0.1)
            guard error == .success else {
                throw error
            }
            let role: String? = try child.getValue(.role)
            guard role == NSAccessibility.Role.tabGroup.rawValue else {
                continue
            }
            let tabs: [AXUIElement] = try child.getValue(.tabs) ?? []
            if tabs.count > 1 {
                return child
            }
        }
        return nil
    }

    /// Wait briefly for accessibility readiness; cancellation ends the wait.
    @MainActor
    static func waitUntilReady(_ check: () -> Readiness) async -> Bool {
        for delay in [Duration.zero, .milliseconds(25), .milliseconds(75), .milliseconds(250)] {
            do {
                if delay > .zero {
                    try await Task.sleep(for: delay)
                }
            } catch {
                return false
            }
            guard !Task.isCancelled else {
                return false
            }
            switch check() {
            case .wait: continue
            case .skip: return false
            case .ready: return !Task.isCancelled
            }
        }
        return false
    }
}
