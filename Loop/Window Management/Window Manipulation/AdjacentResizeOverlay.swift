//
//  AdjacentResizeOverlay.swift
//  Loop
//
//  Draws the same accent border Loop's preview uses around the window whose edge is being
//  dragged (the master window that drives the coupled neighbors).
//

import Defaults
import SwiftUI

/// A borderless panel per indicated window — in practice just the master window. Panels are
/// positioned in AppKit screen coordinates while window frames use Loop's flipped
/// (top-left origin) space.
@MainActor
final class AdjacentResizeOverlay {
    private static var panels: [CGWindowID: NSWindowController] = [:]

    private init() {}

    /// Shows or updates a border around each of the given window frames.
    static func show(frames: [CGWindowID: CGRect], windows: [CGWindowID: Window]) {
        let mainScreen = NSScreen.screens[0]

        for (id, frame) in frames {
            // Hug the window: the preview's outer padding would make the border float away
            // from the frame it is supposed to track
            let rect = frame.flipY(screen: mainScreen)

            if let controller = panels[id] {
                controller.window?.setFrame(rect, display: false)
                continue
            }

            let panel = ActivePanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: true
            )
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = .canJoinAllSpaces
            panel.hasShadow = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = NSWindow.Level(NSWindow.Level.screenSaver.rawValue - 1)
            let cornerRadii: RectangleCornerRadii? = if #available(macOS 26.0, *), let window = windows[id] {
                PreviewViewModel.cornerRadii(for: window)
            } else {
                nil
            }
            panel.contentView = NSHostingView(rootView: AdjacentResizeBorderView(cornerRadii: cornerRadii))
            panel.orderFrontRegardless()

            panels[id] = NSWindowController(window: panel)
        }

        let staleIDs = panels.keys.filter { frames[$0] == nil }
        for id in staleIDs {
            close(id)
        }
    }

    /// Removes every border, e.g. when the drag ends.
    static func hide() {
        for id in Array(panels.keys) {
            close(id)
        }
    }

    private static func close(_ id: CGWindowID) {
        panels[id]?.window?.orderOut(nil)
        panels[id]?.close()
        panels[id] = nil
    }
}

private struct AdjacentResizeBorderView: View {
    /// The window's own radii, so the border follows its corners instead of a fixed radius.
    let cornerRadii: RectangleCornerRadii?

    @ObservedObject private var accentColorController: AccentColorController = .shared

    @Default(.previewBorderThickness) private var previewBorderThickness
    @Default(.previewCornerRadius) private var previewCornerRadius

    private var radii: RectangleCornerRadii {
        cornerRadii ?? RectangleCornerRadii(
            topLeading: previewCornerRadius,
            bottomLeading: previewCornerRadius,
            bottomTrailing: previewCornerRadius,
            topTrailing: previewCornerRadius
        )
    }

    var body: some View {
        UnevenRoundedRectangle(cornerRadii: radii)
            .strokeBorder(
                LinearGradient(
                    gradient: Gradient(colors: [accentColorController.color1, accentColorController.color2]),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: previewBorderThickness
            )
    }
}
