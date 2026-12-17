//
//  WindowOcclusion.swift
//  Loop
//
//  Which windows are actually in the foreground, so adjacent-edge coupling only ever picks
//  windows the user can see.
//

import CoreGraphics
import Foundation

/// Answers "is this window covered by another window?".
///
/// A window with something in front of it is not a coupling candidate: a border the user
/// cannot see should neither be grabbed nor be moved along.
///
/// The stacking order comes from the window server, which lists its windows front to back;
/// `WindowUtility.windowList()` preserves that order. A window counts as covered when a
/// different window in front of it overlaps it; the same window listed twice is one window.
/// Only the windows `WindowUtility.windowList()` returns take part, so windows the window
/// server lists but Loop has no accessible counterpart for cannot hide anything.
enum WindowOcclusion {
    /// One window in the front-to-back order.
    struct LayeredWindow: Equatable, Sendable {
        let id: CGWindowID
        let frame: CGRect
    }

    /// The stacking order at one moment in time, captured once per drag or per action.
    struct Snapshot: Equatable, Sendable {
        /// Windows in the foreground order, frontmost first.
        var frontToBack: [LayeredWindow]

        static let empty = Snapshot(frontToBack: [])

        var isEmpty: Bool {
            frontToBack.isEmpty
        }

        /// Whether a window in front of `id` overlaps `frame`.
        ///
        /// Windows that merely sit next to each other (Loop's tiled layout, with or without
        /// padding) do not overlap, so they never hide one another. A sliver of overlap is
        /// ignored as well, so rounding between the window server's bounds and the
        /// Accessibility API's frames cannot hide a window.
        /// - Parameter tolerance: How far (in points) a window in front has to reach into
        ///   `frame` before it counts as covering it.
        func isCovered(id: CGWindowID, frame: CGRect, tolerance: CGFloat = 1) -> Bool {
            // Not in the list: there is nothing to compare against, so keep the window
            // instead of silently dropping it.
            guard let index = frontToBack.firstIndex(where: { $0.id == id }) else {
                return false
            }

            let probe = frame.insetBy(dx: tolerance, dy: tolerance)
            guard probe.width > 0, probe.height > 0 else {
                return false
            }

            // A second entry with the same ID is the same window listed twice, not something
            // covering it. A different window at the same place is a real stacked window and
            // does cover the one behind it.
            return frontToBack[..<index].contains { entry in
                entry.id != id && entry.frame.intersects(probe)
            }
        }
    }

    /// Builds a snapshot from windows that are already in front-to-back order.
    static func snapshot(frontToBack: [(id: CGWindowID, frame: CGRect)]) -> Snapshot {
        Snapshot(frontToBack: frontToBack.map { LayeredWindow(id: $0.id, frame: $0.frame) })
    }
}
