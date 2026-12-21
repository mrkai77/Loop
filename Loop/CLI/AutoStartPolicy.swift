//
//  AutoStartPolicy.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import Foundation

/// Whether a command that couldn't reach Loop should start it, and how long to wait for its socket
enum AutoStartPolicy {
    enum Action: Equatable {
        case fail
        case wait
        case open
    }

    /// Only starts Loop when nothing is listening; a running instance that hasn't opened its socket yet is waited on instead
    static func action(errno: Int32, noLaunch: Bool, otherInstanceRunning: @autoclosure () -> Bool) -> Action {
        guard !noLaunch, errno == ENOENT || errno == ECONNREFUSED else {
            return .fail
        }
        return otherInstanceRunning() ? .wait : .open
    }

    static func deadline(start: TimeInterval) -> TimeInterval {
        start + 10
    }

    static func retryDelay(now: TimeInterval, deadline: TimeInterval) -> TimeInterval? {
        guard now < deadline else { return nil }
        return min(0.1, deadline - now)
    }
}
