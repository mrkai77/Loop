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

    /// The first nonempty AX list identifies the selected windows of restored groups.
    /// A later tab has its own ID, but resizing it would move an existing group.
    struct WindowTracker {
        private var seen: Set<CGWindowID>
        private var launchIDs: Set<CGWindowID>?

        init(start: ObservationStart, listed: Set<CGWindowID>) {
            switch start {
            case .launch:
                self.seen = []
                self.launchIDs = listed.isEmpty ? nil : listed
            case let .running(existing):
                self.seen = existing.union(listed)
                self.launchIDs = []
            }
        }

        /// Claim an ID before checking its frame. Skipped and timed-out windows must
        /// stay seen even if AX reports them again through a different element.
        mutating func claim(_ id: CGWindowID) -> Bool {
            id != kCGNullWindowID && seen.insert(id).inserted
        }

        /// AX may be empty when the workspace announces a launch. Capture the
        /// entire first batch, even when its first window cannot be resized.
        mutating func captureLaunchWindows(_ listed: Set<CGWindowID>) {
            if launchIDs == nil, !listed.isEmpty {
                launchIDs = listed
            }
        }

        /// If AX never listed a launch window during the retries, a later tab
        /// must not inherit the opportunity to place a restored group.
        mutating func finishLaunchIfUnresolved() {
            if launchIDs == nil {
                launchIDs = []
            }
        }

        func readiness(for id: CGWindowID, isListed: Bool, hasMultipleTabs: Bool) -> Readiness {
            // AX can announce a background tab first. Only the selected tab is listed.
            guard isListed else {
                return .wait
            }
            if hasMultipleTabs, launchIDs?.contains(id) != true {
                return .skip
            }
            return .ready
        }
    }

    /// Check direct window children only; do not search through app content.
    static func hasMultipleWindowTabs(_ window: AXUIElement) throws -> Bool {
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
                return true
            }
        }
        return false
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
