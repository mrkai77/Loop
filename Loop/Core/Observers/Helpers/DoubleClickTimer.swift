//
//  DoubleClickTimer.swift
//  Loop
//
//  Created by Kai Azim on 2025-10-27.
//

import AppKit

/// A utility class that detects double-click (double-press) events within a specified time interval.
///
/// It tracks the timing of successive trigger actions (such as key presses) and determines whether
/// two occur within the system-defined (and user-customizable) `NSEvent.doubleClickInterval`.
/// Both the press duration and the interval between presses must be within the threshold for a
/// double-click to register.
/// The interval is capped at 0.4 seconds and both presses must come from the same trigger or bypass keybind.
final class DoubleClickTimer {
    private struct Press {
        let time: Date
        let keybindID: UUID?
    }

    private var lastPress: Press?
    private var lastRelease: Press?
    private var doubleClickInterval: TimeInterval {
        min(NSEvent.doubleClickInterval, 0.4) // never slower than 0.4 s
    }

    /// Handles a key down event.
    /// Records the press and returns whether it completes a double-press.
    /// - Parameters:
    ///   - keybindID: The bypass keybind's ID, or nil for the trigger.
    ///   - isRepeat: Whether the event is a key repeat.
    ///   - now: The time of the event.
    func handleKeyDown(keybindID: UUID? = nil, isRepeat: Bool = false, now: Date = .now) -> Bool {
        guard !isRepeat else { return false }
        lastPress = Press(time: now, keybindID: keybindID)
        // A trigger press can come just before the key of a bypass keybind
        guard let lastRelease, lastRelease.keybindID == keybindID,
              now.timeIntervalSince(lastRelease.time) < doubleClickInterval else { return false }

        self.lastRelease = nil
        return true
    }

    /// Handles a key up event.
    /// Only records the release time if the press was quick (within doubleClickInterval).
    /// A long press cancels the double-click sequence.
    func handleKeyUp(now: Date = .now) {
        // Only consider this a valid "click" if the key was pressed quickly.
        // If the key was held for too long, don't start/continue the double-click timer.
        if let lastPress, now.timeIntervalSince(lastPress.time) < doubleClickInterval {
            lastRelease = Press(time: now, keybindID: lastPress.keybindID)
        } else {
            lastRelease = nil
        }
        lastPress = nil
    }

    func reset() {
        lastPress = nil
        lastRelease = nil
    }
}
