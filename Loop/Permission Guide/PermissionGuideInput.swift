//
//  PermissionGuideInput.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import AppKit

/// Notices clicks and scrolls anywhere, without an event tap or any permission.
/// It compares the session's event counters between polls, so a click is placed wherever the cursor is at the
/// next poll.
struct GlobalInputPoller {
    struct Event: Equatable {
        enum Kind {
            case click
            case scroll
        }

        var kind: Kind
        /// In Quartz coordinates.
        var location: CGPoint
        var date: Date
    }

    private var lastClickCount = Self.count(.leftMouseDown)
    private var lastScrollCount = Self.count(.scrollWheel)

    mutating func poll(now: Date = .now) -> [Event] {
        let clickCount = Self.count(.leftMouseDown)
        let scrollCount = Self.count(.scrollWheel)
        defer {
            lastClickCount = clickCount
            lastScrollCount = scrollCount
        }

        let location = CGEvent(source: nil)?.location ?? .zero
        var events: [Event] = []

        let newClicks = clickCount &- lastClickCount
        if newClicks > 0, newClicks < 50 {
            events += Array(repeating: Event(kind: .click, location: location, date: now), count: Int(newClicks))
        }

        if scrollCount != lastScrollCount {
            events.append(Event(kind: .scroll, location: location, date: now))
        }

        return events
    }

    private static func count(_ type: CGEventType) -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }
}

/// Notices when any app opens a menu, through HIToolbox's distributed notifications, which need no permission.
/// Once Loop has requested access, System Settings' + button opens a menu, and menus aren't windows.
@MainActor
final class MenuTrackingObserver {
    private(set) var isTracking = false
    /// The app that was frontmost when tracking began.
    private(set) var frontmostPID: pid_t?

    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    init() {
        let center = DistributedNotificationCenter.default()
        let notifications: [(String, Bool)] = [
            ("com.apple.HIToolbox.beginMenuTrackingNotification", true),
            ("com.apple.HIToolbox.endMenuTrackingNotification", false)
        ]

        for (name, isTracking) in notifications {
            observers.append(center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isTracking = isTracking
                    self?.frontmostPID = isTracking ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
                }
            })
        }
    }

    deinit {
        for observer in observers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }
}

/// Tells the two halves of the review sheet apart, since its frame doesn't change as the user clicks OK.
///
/// It counts clicks on the column of OK buttons, and moves on `allowDelay` after the first one in case some
/// were missed. Undo buttons sit in the same column, so the count can't be shown as confirmation.
struct PermissionReviewTracker {
    enum Phase {
        case confirmPermissions
        case allow
    }

    var permissionCount = 5
    var allowDelay: TimeInterval = 8

    private(set) var okClicks = 0
    private var sheetID: CGWindowID?
    private var firstOKClick: Date?

    mutating func reset() {
        sheetID = nil
        okClicks = 0
        firstOKClick = nil
    }

    mutating func register(_ event: GlobalInputPoller.Event, in detection: PermissionGuideDetection) {
        guard
            event.kind == .click,
            detection.anchor.contains(event.location),
            SystemSettingsWindowReader.isInOKColumn(event.location, sheet: detection.anchor, isRTL: detection.isRTL)
        else {
            return
        }

        okClicks += 1
        firstOKClick = firstOKClick ?? event.date
    }

    mutating func phase(for detection: PermissionGuideDetection, now: Date) -> Phase {
        if detection.anchorID != sheetID {
            reset()
            sheetID = detection.anchorID
        }

        if okClicks >= permissionCount {
            return .allow
        }

        if let firstOKClick, now.timeIntervalSince(firstOKClick) >= allowDelay {
            return .allow
        }

        return .confirmPermissions
    }
}
