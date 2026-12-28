//
//  AdjacentEdgeMath.swift
//  Loop
//
//  Pure geometry behind adjacent-edge coupled resizing: when a resize moves an edge of a
//  window that is flush with another window, the neighbor's shared border moves along too.
//  Kept free of AppKit/AX/Defaults dependencies so it can be unit-tested in isolation
//  (SwiftUI is only imported for `Edge`, which this file shares with the rest of Loop).
//

import CoreGraphics
import Foundation
import SwiftUI

/// Pure frame math for adjacent-edge coupled resizing. All rects must share one coordinate
/// space (Loop compares window frames against `NSScreen.cgSafeScreenFrame`, i.e. CG coordinates).
enum AdjacentEdgeMath {
    /// A window that may be coupled to the resized window.
    struct Neighbor: Equatable, Sendable {
        var id: CGWindowID
        var frame: CGRect
        var minimumSize: CGSize
        var resizable: Bool
        /// The neighbor's frame at mouse-down, used to keep its far edge anchored.
        var anchorFrame: CGRect?
    }

    /// A new frame for a coupled neighbor.
    struct Adjustment: Equatable, Sendable {
        let id: CGWindowID
        let frame: CGRect
        /// Which edge of the resized window this neighbor was coupled to, matched before any
        /// clamping — nil when the adjustment comes from a caller that doesn't track edges.
        let edge: Edge?
        /// Which side of that edge the neighbor lies on.
        let isPositive: Bool?

        init(id: CGWindowID, frame: CGRect, edge: Edge? = nil, isPositive: Bool? = nil) {
            self.id = id
            self.frame = frame
            self.edge = edge
            self.isPositive = isPositive
        }

        /// The neighbor's edge that lies on the shared border.
        var neighborEdge: Edge? {
            guard let edge, let isPositive else { return nil }
            switch edge {
            case .leading, .trailing:
                return isPositive ? .leading : .trailing
            case .top, .bottom:
                return isPositive ? .top : .bottom
            }
        }
    }

    /// A coupled neighbor is never resized below this, even if it reports a smaller minimum.
    static let hardMinimumSize = CGSize(width: 100, height: 100)
    /// Edge movements smaller than this are ignored.
    static let movementEpsilon: CGFloat = 1

    /// Whether the change from `original` to `target` resized the window rather than moved it.
    /// A move shifts opposite edges by the same amount; a resize does not.
    static func isResize(from original: CGRect, to target: CGRect) -> Bool {
        let deltaMinX = target.minX - original.minX
        let deltaMaxX = target.maxX - original.maxX
        let deltaMinY = target.minY - original.minY
        let deltaMaxY = target.maxY - original.maxY

        guard abs(deltaMinX) > movementEpsilon
            || abs(deltaMaxX) > movementEpsilon
            || abs(deltaMinY) > movementEpsilon
            || abs(deltaMaxY) > movementEpsilon
        else {
            return false
        }

        let isHorizontalMove = abs(deltaMinX - deltaMaxX) <= movementEpsilon
        let isVerticalMove = abs(deltaMinY - deltaMaxY) <= movementEpsilon
        return !(isHorizontalMove && isVerticalMove)
    }

    /// Computes the frame adjustments for neighbors whose border is flush with an edge of
    /// `original` that moved in `target`.
    /// - Parameters:
    ///   - original: The resized window's frame before the action.
    ///   - target: The resized window's frame after the action.
    ///   - neighbors: Candidate windows on the same screen.
    ///   - bounds: The bounds (screen frame) coupled windows must stay within.
    ///   - tolerance: Maximum distance between edges to count as flush.
    ///   - gap: The padding gap Loop keeps between tiled windows at a shared edge.
    ///   - includeAlignedEdges: Whether windows whose matching edge is aligned with the moved
    ///     one, but that only touch it at a corner, also follow (used while dragging an edge).
    static func adjustments(
        original: CGRect,
        target: CGRect,
        neighbors: [Neighbor],
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat = 0,
        includeAlignedEdges: Bool = false
    ) -> [Adjustment] {
        guard isUsable(original), isUsable(target),
              !neighbors.isEmpty
        else {
            return []
        }

        var frames: [CGWindowID: CGRect] = [:]
        var coupled: [CGWindowID: (edge: Edge, isPositive: Bool)] = [:]
        for neighbor in neighbors {
            frames[neighbor.id] = neighbor.frame
        }

        adjustHorizontal(original: original, target: target, neighbors: neighbors, frames: &frames, coupled: &coupled, bounds: bounds, tolerance: tolerance, gap: gap, includeAlignedEdges: includeAlignedEdges)
        adjustVertical(original: original, target: target, neighbors: neighbors, frames: &frames, coupled: &coupled, bounds: bounds, tolerance: tolerance, gap: gap, includeAlignedEdges: includeAlignedEdges)

        let originalFrames = Dictionary(uniqueKeysWithValues: neighbors.map { ($0.id, $0.frame) })
        return frames
            .compactMap { id, frame -> Adjustment? in
                guard frame != originalFrames[id] else { return nil }
                return Adjustment(id: id, frame: frame, edge: coupled[id]?.edge, isPositive: coupled[id]?.isPositive)
            }
            .sorted { $0.id < $1.id }
    }

    /// The frame a coupled neighbor should end up with once the resized window settles.
    /// Unlike the incremental adjustments this is not tolerance-limited: it is only ever
    /// applied to windows that were coupled during the drag, so it just closes whatever
    /// distance the last, unprocessed delta left behind.
    static func snappedFrame(
        for neighbor: Neighbor,
        target: CGRect,
        edge: Edge,
        isPositive: Bool,
        gap: CGFloat,
        bounds: CGRect
    ) -> CGRect {
        let horizontal: Bool
        let newLine: CGFloat
        let appliedGap: CGFloat
        let minimum: CGFloat

        switch (edge, isPositive) {
        case (.trailing, true):
            (horizontal, newLine, appliedGap) = (true, target.maxX, gap)
            minimum = max(neighbor.minimumSize.width, hardMinimumSize.width)
        case (.trailing, false):
            (horizontal, newLine, appliedGap) = (true, target.maxX, 0)
            minimum = max(neighbor.minimumSize.width, hardMinimumSize.width)
        case (.leading, true):
            (horizontal, newLine, appliedGap) = (true, target.minX, 0)
            minimum = max(neighbor.minimumSize.width, hardMinimumSize.width)
        case (.leading, false):
            (horizontal, newLine, appliedGap) = (true, target.minX, -gap)
            minimum = max(neighbor.minimumSize.width, hardMinimumSize.width)
        case (.bottom, true):
            (horizontal, newLine, appliedGap) = (false, target.maxY, gap)
            minimum = max(neighbor.minimumSize.height, hardMinimumSize.height)
        case (.bottom, false):
            (horizontal, newLine, appliedGap) = (false, target.maxY, 0)
            minimum = max(neighbor.minimumSize.height, hardMinimumSize.height)
        case (.top, true):
            (horizontal, newLine, appliedGap) = (false, target.minY, 0)
            minimum = max(neighbor.minimumSize.height, hardMinimumSize.height)
        case (.top, false):
            (horizontal, newLine, appliedGap) = (false, target.minY, -gap)
            minimum = max(neighbor.minimumSize.height, hardMinimumSize.height)
        }

        return clampedFrame(
            neighbor.frame,
            anchorFrame: neighbor.anchorFrame,
            horizontal: horizontal,
            newLine: newLine,
            gap: appliedGap,
            isPositive: isPositive,
            minimum: minimum,
            bounds: bounds
        )
    }

    /// Keeps the size an app accepted, but moves the frame so its far edge returns to
    /// `anchorFrame`'s far edge on the side of the shared border.
    static func preservingFarEdge(
        _ frame: CGRect,
        anchorFrame: CGRect,
        edge: Edge,
        isPositive: Bool
    ) -> CGRect {
        switch edge {
        case .leading, .trailing:
            let x = isPositive ? anchorFrame.maxX - frame.width : anchorFrame.minX
            return CGRect(x: x, y: frame.minY, width: frame.width, height: frame.height)
        case .top, .bottom:
            let y = isPositive ? anchorFrame.maxY - frame.height : anchorFrame.minY
            return CGRect(x: frame.minX, y: y, width: frame.width, height: frame.height)
        }
    }

    // MARK: - Horizontal axis (leading/trailing edges)

    private static func adjustHorizontal(
        original: CGRect,
        target: CGRect,
        neighbors: [Neighbor],
        frames: inout [CGWindowID: CGRect],
        coupled: inout [CGWindowID: (edge: Edge, isPositive: Bool)],
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat,
        includeAlignedEdges: Bool
    ) {
        // Trailing edge: the border line at original.maxX
        if abs(target.maxX - original.maxX) > movementEpsilon {
            adjustEdge(
                line: original.maxX,
                newLine: target.maxX,
                seedSpanMin: original.minY,
                seedSpanMax: original.maxY,
                horizontal: true,
                isTrailing: true,
                neighbors: neighbors,
                frames: &frames,
                coupled: &coupled,
                bounds: bounds,
                tolerance: tolerance,
                gap: gap,
                includeAlignedEdges: includeAlignedEdges
            )
        }

        // Leading edge: the border line at original.minX
        if abs(target.minX - original.minX) > movementEpsilon {
            adjustEdge(
                line: original.minX,
                newLine: target.minX,
                seedSpanMin: original.minY,
                seedSpanMax: original.maxY,
                horizontal: true,
                isTrailing: false,
                neighbors: neighbors,
                frames: &frames,
                coupled: &coupled,
                bounds: bounds,
                tolerance: tolerance,
                gap: gap,
                includeAlignedEdges: includeAlignedEdges
            )
        }
    }

    // MARK: - Vertical axis (top/bottom edges; minY is treated as top, matching `Edge`)

    private static func adjustVertical(
        original: CGRect,
        target: CGRect,
        neighbors: [Neighbor],
        frames: inout [CGWindowID: CGRect],
        coupled: inout [CGWindowID: (edge: Edge, isPositive: Bool)],
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat,
        includeAlignedEdges: Bool
    ) {
        // Bottom edge: the border line at original.maxY
        if abs(target.maxY - original.maxY) > movementEpsilon {
            adjustEdge(
                line: original.maxY,
                newLine: target.maxY,
                seedSpanMin: original.minX,
                seedSpanMax: original.maxX,
                horizontal: false,
                isTrailing: true,
                neighbors: neighbors,
                frames: &frames,
                coupled: &coupled,
                bounds: bounds,
                tolerance: tolerance,
                gap: gap,
                includeAlignedEdges: includeAlignedEdges
            )
        }

        // Top edge: the border line at original.minY
        if abs(target.minY - original.minY) > movementEpsilon {
            adjustEdge(
                line: original.minY,
                newLine: target.minY,
                seedSpanMin: original.minX,
                seedSpanMax: original.maxX,
                horizontal: false,
                isTrailing: false,
                neighbors: neighbors,
                frames: &frames,
                coupled: &coupled,
                bounds: bounds,
                tolerance: tolerance,
                gap: gap,
                includeAlignedEdges: includeAlignedEdges
            )
        }
    }

    // MARK: - Shared border lines

    /// A window edge that sits on the border line being moved.
    private struct LineCandidate {
        let neighbor: Neighbor
        /// Whether the window lies on the positive side of the line (its near edge is the line).
        let isPositive: Bool
        /// The window's extent along the line.
        let spanMin: CGFloat
        let spanMax: CGFloat
    }

    /// Moves every window edge that sits on one border line, so windows sharing an alignment
    /// (e.g. one window on the left, two stacked on the right) all follow the same divider.
    private static func adjustEdge(
        line: CGFloat,
        newLine: CGFloat,
        seedSpanMin: CGFloat,
        seedSpanMax: CGFloat,
        horizontal: Bool,
        isTrailing: Bool,
        neighbors: [Neighbor],
        frames: inout [CGWindowID: CGRect],
        coupled: inout [CGWindowID: (edge: Edge, isPositive: Bool)],
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat,
        includeAlignedEdges: Bool
    ) {
        let candidates = connectedCandidates(
            candidatesOnLine(neighbors: neighbors, line: line, horizontal: horizontal, tolerance: tolerance, gap: gap),
            seedSpanMin: seedSpanMin,
            seedSpanMax: seedSpanMax,
            tolerance: tolerance,
            gap: gap,
            movedEdgeIsTrailing: isTrailing,
            includeAlignedEdges: includeAlignedEdges
        )

        let edge: Edge = horizontal ? (isTrailing ? .trailing : .leading) : (isTrailing ? .bottom : .top)

        for candidate in candidates {
            guard candidate.neighbor.resizable, let frame = frames[candidate.neighbor.id] else { continue }

            // Resize in place, keeping the window's far edge fixed. Windows on the far side
            // of the line keep the padding gap; windows sharing the dragged window's own edge
            // simply end on the line.
            let gapOnSide = candidate.isPositive
                ? (isTrailing ? gap : 0)
                : (isTrailing ? 0 : -gap)

            let minimum = horizontal
                ? max(candidate.neighbor.minimumSize.width, hardMinimumSize.width)
                : max(candidate.neighbor.minimumSize.height, hardMinimumSize.height)

            frames[candidate.neighbor.id] = clampedFrame(
                frame,
                anchorFrame: candidate.neighbor.anchorFrame,
                horizontal: horizontal,
                newLine: newLine,
                gap: gapOnSide,
                isPositive: candidate.isPositive,
                minimum: minimum,
                bounds: bounds
            )
            coupled[candidate.neighbor.id] = (edge, candidate.isPositive)
        }
    }

    /// Resizes `frame` in place so its near edge sits `gap` past `newLine`, keeping the far
    /// edge fixed, never shrinking below `minimum`, and staying inside `bounds`.
    private static func clampedFrame(
        _ frame: CGRect,
        anchorFrame: CGRect?,
        horizontal: Bool,
        newLine: CGFloat,
        gap: CGFloat,
        isPositive: Bool,
        minimum: CGFloat,
        bounds: CGRect
    ) -> CGRect {
        let farFrame = anchorFrame ?? frame

        if horizontal {
            if isPositive {
                let farEdge = farFrame.maxX
                var minX = max(newLine + gap, bounds.minX)
                var width = farEdge - minX
                if width < minimum {
                    width = minimum
                    minX = farEdge - minimum
                }
                return CGRect(x: minX, y: frame.minY, width: width, height: frame.height)
            } else {
                let farEdge = farFrame.minX
                let maxX = min(newLine + gap, bounds.maxX)
                let width = max(minimum, maxX - farEdge)
                return CGRect(x: farEdge, y: frame.minY, width: width, height: frame.height)
            }
        } else {
            if isPositive {
                let farEdge = farFrame.maxY
                var minY = max(newLine + gap, bounds.minY)
                var height = farEdge - minY
                if height < minimum {
                    height = minimum
                    minY = farEdge - minimum
                }
                return CGRect(x: frame.minX, y: minY, width: frame.width, height: height)
            } else {
                let farEdge = farFrame.minY
                let maxY = min(newLine + gap, bounds.maxY)
                let height = max(minimum, maxY - farEdge)
                return CGRect(x: frame.minX, y: farEdge, width: frame.width, height: height)
            }
        }
    }

    private static func candidatesOnLine(
        neighbors: [Neighbor],
        line: CGFloat,
        horizontal: Bool,
        tolerance: CGFloat,
        gap: CGFloat
    ) -> [LineCandidate] {
        neighbors.compactMap { neighbor in
            let nearMin = horizontal ? neighbor.frame.minX : neighbor.frame.minY
            let nearMax = horizontal ? neighbor.frame.maxX : neighbor.frame.maxY
            let spanMin = horizontal ? neighbor.frame.minY : neighbor.frame.minX
            let spanMax = horizontal ? neighbor.frame.maxY : neighbor.frame.maxX

            // Match around both expected positions — flush with the line, or one padding gap
            // away from it — so the tolerance doesn't have to grow with the padding
            if abs(nearMin - line) <= tolerance || abs(nearMin - (line + gap)) <= tolerance {
                return LineCandidate(neighbor: neighbor, isPositive: true, spanMin: spanMin, spanMax: spanMax)
            }

            if abs(nearMax - line) <= tolerance || abs(nearMax - (line - gap)) <= tolerance {
                return LineCandidate(neighbor: neighbor, isPositive: false, spanMin: spanMin, spanMax: spanMax)
            }

            return nil
        }
    }

    /// Keeps only the windows whose extent along the line connects to the resized window,
    /// walking through touching spans so a whole column/row moves as one.
    private static func connectedCandidates(
        _ candidates: [LineCandidate],
        seedSpanMin: CGFloat,
        seedSpanMax: CGFloat,
        tolerance: CGFloat,
        gap: CGFloat,
        movedEdgeIsTrailing: Bool,
        includeAlignedEdges: Bool
    ) -> [LineCandidate] {
        guard !candidates.isEmpty else { return [] }

        var included = Set<Int>()
        var queue: [Int] = []

        // Seed with windows that overlap the resized window along the line. A window beside it
        // only touches that span at a corner, so it is reached through the chain below —
        // unless aligned edges are included: then a window whose edge on the line is the same
        // edge being dragged (both tops, both bottoms, …) follows too. A window with a
        // perpendicular edge merely touching at a corner still never couples.
        for (index, candidate) in candidates.enumerated() {
            let overlaps = perpendicularOverlap(candidate.spanMin, candidate.spanMax, seedSpanMin, seedSpanMax) > 0
            let aligned = includeAlignedEdges
                && candidate.isPositive == !movedEdgeIsTrailing
                && spansConnect(candidate.spanMin, candidate.spanMax, seedSpanMin, seedSpanMax, tolerance + gap)

            if overlaps || aligned {
                included.insert(index)
                queue.append(index)
            }
        }

        while let index = queue.popLast() {
            let current = candidates[index]
            for (otherIndex, other) in candidates.enumerated() where !included.contains(otherIndex) {
                if spansConnect(current.spanMin, current.spanMax, other.spanMin, other.spanMax, tolerance + gap) {
                    included.insert(otherIndex)
                    queue.append(otherIndex)
                }
            }
        }

        return included.sorted().map { candidates[$0] }
    }

    private static func spansConnect(_ aMin: CGFloat, _ aMax: CGFloat, _ bMin: CGFloat, _ bMax: CGFloat, _ tolerance: CGFloat) -> Bool {
        // Overlapping or touching spans, allowing a gap up to the tolerance
        min(aMax, bMax) - max(aMin, bMin) >= -tolerance
    }

    // MARK: - Helpers

    private static func perpendicularOverlap(_ aMin: CGFloat, _ aMax: CGFloat, _ bMin: CGFloat, _ bMax: CGFloat) -> CGFloat {
        min(aMax, bMax) - max(aMin, bMin)
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        !CGRectIsNull(rect) && !CGRectIsInfinite(rect) &&
            rect.origin.x.isFinite && rect.origin.y.isFinite &&
            rect.size.width.isFinite && rect.size.height.isFinite
    }
}
