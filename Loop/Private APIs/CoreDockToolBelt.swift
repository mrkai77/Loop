//
//  CoreDockToolBelt.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-21.
//

import CoreGraphics
import Scribe

/// A wrapper for functions defined in `HIServicesSymbolLoader`
@Loggable(style: .static)
enum CoreDockToolBelt {
    /// Whether the Dock can carry windows between spaces
    static var canDragWindows: Bool {
        HIServicesSymbolLoader.CoreDockSendDragWindowMessage != nil
    }

    /// Makes the Dock treat the window as if the user were dragging it, so it follows space switches.
    /// Every `beginDraggingWindow` must be balanced by `endDraggingWindow`.
    static func beginDraggingWindow(_ windowID: CGWindowID) {
        sendDragWindowMessage(.begin, windowID: windowID)
    }

    static func endDraggingWindow(_ windowID: CGWindowID) {
        sendDragWindowMessage(.end, windowID: windowID)
    }

    private static func sendDragWindowMessage(_ message: CoreDockDragWindowMessage, windowID: CGWindowID) {
        guard let CoreDockSendDragWindowMessage = HIServicesSymbolLoader.CoreDockSendDragWindowMessage else {
            log.error("Failed to load HIServices symbols in \(#function)")
            return
        }

        CoreDockSendDragWindowMessage(message.rawValue, windowID)
    }
}
