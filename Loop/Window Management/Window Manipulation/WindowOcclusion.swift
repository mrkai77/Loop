//
//  WindowOcclusion.swift
//  Loop
//
//  Which windows are actually in the foreground, so adjacent-edge coupling only ever picks
//  windows the user can see.
//

import CoreGraphics
import Foundation
import SwiftUI

/// Answers "is this window covered by another window?".
///
/// A window is only dropped when every border is hidden by windows in front of it. Coupling
/// then checks the exact shared border, so a mostly covered window still couples while a
/// border the user cannot see is neither grabbed nor moved along.
///
/// The stacking order comes from the window server, which lists its windows front to back.
/// The same window listed twice is one window, and a server entry only takes part once it
/// resolves through Accessibility, so a stale entry cannot hide anything.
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

        /// Whether every border of the window is hidden by windows in front of it.
        ///
        /// A window with even one visible border can still be grabbed and moved, so this is
        /// deliberately more permissive than an overlap test. Coupling then checks the exact
        /// shared border with `isBorderCovered`.
        /// - Parameter tolerance: How far (in points) a window in front has to reach into
        ///   `frame` before it counts as covering a border.
        func isCovered(id: CGWindowID, frame: CGRect, tolerance: CGFloat = 1) -> Bool {
            [Edge.leading, .trailing, .top, .bottom].allSatisfy { edge in
                isBorderCovered(
                    id: id,
                    frame: frame,
                    edge: edge,
                    sharedWith: frame,
                    tolerance: tolerance
                )
            }
        }

        /// Whether a window in front covers the part of `edge` that `frame` shares with `other`.
        ///
        /// Only the shared span is checked, so a window that is partly covered elsewhere still
        /// couples. A window in front has to reach `tolerance` into `frame` and cover at least
        /// half of the shared span, which keeps rounding slivers and corner overlap from hiding
        /// a border the user can still see.
        func isBorderCovered(
            id: CGWindowID,
            frame: CGRect,
            edge: Edge,
            sharedWith other: CGRect,
            tolerance: CGFloat = 1
        ) -> Bool {
            guard let index = frontToBack.firstIndex(where: { $0.id == id }) else {
                return false
            }

            let depth = max(tolerance, 0.5)
            let strip: CGRect
            let sharedSpan: CGFloat
            let borderIsVertical: Bool

            switch edge {
            case .leading, .trailing:
                let minY = max(frame.minY, other.minY)
                let maxY = min(frame.maxY, other.maxY)
                sharedSpan = maxY - minY
                guard sharedSpan > 0 else { return false }
                strip = CGRect(
                    x: edge == .leading ? frame.minX : frame.maxX - depth,
                    y: minY,
                    width: depth,
                    height: sharedSpan
                )
                borderIsVertical = true
            case .top, .bottom:
                let minX = max(frame.minX, other.minX)
                let maxX = min(frame.maxX, other.maxX)
                sharedSpan = maxX - minX
                guard sharedSpan > 0 else { return false }
                strip = CGRect(
                    x: minX,
                    y: edge == .top ? frame.minY : frame.maxY - depth,
                    width: sharedSpan,
                    height: depth
                )
                borderIsVertical = false
            }

            return frontToBack[..<index].contains { entry in
                guard entry.id != id else { return false }
                let overlap = entry.frame.intersection(strip)
                guard !overlap.isNull, !overlap.isEmpty else { return false }
                let reachesIn = borderIsVertical ? overlap.width : overlap.height
                guard reachesIn >= depth else { return false }
                let coveredSpan = borderIsVertical ? overlap.height : overlap.width
                return coveredSpan >= sharedSpan / 2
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
