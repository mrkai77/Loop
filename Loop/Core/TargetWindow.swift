//
//  TargetWindow.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-23.
//

/// The window a trigger opens Loop on
enum TargetWindow {
    /// The window under the cursor or the frontmost one, depending on the user's settings
    case fallback
    case window(Window)
    /// For actions that don't act on a window, like switching desktops
    case noWindow
}
