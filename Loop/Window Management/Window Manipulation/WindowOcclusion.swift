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

        /// Whether a window in front of `id` mostly hides it.
        ///
        /// Windows that merely sit next to each other (Loop's tiled layout, with or without
        /// padding) do not overlap, so they never hide one another. A window that something
        /// in front of it only partly covers stays a candidate: a shared border or a window
        /// tucked behind a smaller one leaves most of it visible, and that visible part is
        /// exactly what the user grabs and moves.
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

            let halfArea = probe.width * probe.height / 2

            // A second entry with the same ID is the same window listed twice, not something
            // covering it. A different window counts as covering it when it hides at least
            // half of it, so a sliver or a partial overlap never drops a window.
            return frontToBack[..<index].contains { entry in
                guard entry.id != id else { return false }
                let overlap = entry.frame.intersection(probe)
                guard !overlap.isNull, !overlap.isEmpty else { return false }
                return overlap.width * overlap.height >= halfArea
            }
        }
    }

    /// Builds a snapshot from windows that are already in front-to-back order.
    static func snapshot(frontToBack: [(id: CGWindowID, frame: CGRect)]) -> Snapshot {
        Snapshot(frontToBack: frontToBack.map { LayeredWindow(id: $0.id, frame: $0.frame) })
    }

    /// Builds a snapshot without server entries that could not be resolved through AX.
    static func snapshot(
        frontToBack: [(id: CGWindowID, frame: CGRect)],
        resolvedIDs: Set<CGWindowID>
    ) -> Snapshot {
        snapshot(frontToBack: frontToBack.filter { resolvedIDs.contains($0.id) })
    }
}
