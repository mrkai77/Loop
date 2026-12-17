//
//  AdjacentEdgeMath.swift
//  Loop
//
//  Pure geometry behind adjacent-edge coupled resizing: when a resize moves an edge of a
//  window that is flush with another window, the neighbor's shared border moves along too.
//  Kept free of AppKit/AX/Defaults dependencies so it can be unit-tested in isolation.
//

import CoreGraphics
import Foundation

/// Pure frame math for adjacent-edge coupled resizing. All rects must share one coordinate
/// space (Loop compares window frames against `NSScreen.cgSafeScreenFrame`, i.e. CG coordinates).
enum AdjacentEdgeMath {
    /// A window that may be coupled to the resized window.
    struct Neighbor: Equatable, Sendable {
        var id: CGWindowID
        var frame: CGRect
        var minimumSize: CGSize
        var resizable: Bool
    }

    /// A new frame for a coupled neighbor.
    struct Adjustment: Equatable, Sendable {
        let id: CGWindowID
        let frame: CGRect
    }

    /// Edges within this distance of each other are considered flush.
    static let defaultTolerance: CGFloat = 6
    /// Minimum overlap on the perpendicular axis for two windows to count as sharing a border,
    /// so windows that merely touch at a corner are not coupled.
    static let minimumPerpendicularOverlap: CGFloat = 20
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
    static func adjustments(
        original: CGRect,
        target: CGRect,
        neighbors: [Neighbor],
        bounds: CGRect,
        tolerance: CGFloat = defaultTolerance,
        gap: CGFloat = 0
    ) -> [Adjustment] {
        guard isUsable(original), isUsable(target),
              !neighbors.isEmpty
        else {
            return []
        }

        var frames: [CGWindowID: CGRect] = [:]
        for neighbor in neighbors {
            frames[neighbor.id] = neighbor.frame
        }

        adjustHorizontal(original: original, target: target, neighbors: neighbors, frames: &frames, bounds: bounds, tolerance: tolerance, gap: gap)
        adjustVertical(original: original, target: target, neighbors: neighbors, frames: &frames, bounds: bounds, tolerance: tolerance, gap: gap)

        let originalFrames = Dictionary(uniqueKeysWithValues: neighbors.map { ($0.id, $0.frame) })
        return frames
            .compactMap { id, frame in
                guard frame != originalFrames[id] else { return nil }
                return Adjustment(id: id, frame: frame)
            }
            .sorted { $0.id < $1.id }
    }

    /// Which edge of the resized window a neighbor was coupled to.
    enum CoupledEdge: Hashable, Sendable {
        case leading, trailing, top, bottom
    }

    /// The frame a coupled neighbor should end up with once the resized window settles.
    /// Unlike the incremental adjustments this is not tolerance-limited: it is only ever
    /// applied to windows that were coupled during the drag, so it just closes whatever
    /// distance the last, unprocessed delta left behind.
    static func snappedFrame(
        for neighbor: Neighbor,
        target: CGRect,
        edge: CoupledEdge,
        isPositive: Bool,
        gap: CGFloat,
        bounds: CGRect
    ) -> CGRect {
        var frame = neighbor.frame
        let minWidth = max(neighbor.minimumSize.width, hardMinimumSize.width)
        let minHeight = max(neighbor.minimumSize.height, hardMinimumSize.height)

        switch (edge, isPositive) {
        case (.trailing, true):
            var minX = max(target.maxX + gap, bounds.minX)
            var width = frame.maxX - minX
            if width < minWidth {
                width = minWidth
                minX = frame.maxX - minWidth
            }
            frame = CGRect(x: minX, y: frame.minY, width: width, height: frame.height)

        case (.trailing, false):
            let maxX = min(target.maxX, bounds.maxX)
            frame = CGRect(x: frame.minX, y: frame.minY, width: max(minWidth, maxX - frame.minX), height: frame.height)

        case (.leading, true):
            var minX = max(target.minX, bounds.minX)
            var width = frame.maxX - minX
            if width < minWidth {
                width = minWidth
                minX = frame.maxX - minWidth
            }
            frame = CGRect(x: minX, y: frame.minY, width: width, height: frame.height)

        case (.leading, false):
            let maxX = min(target.minX - gap, bounds.maxX)
            frame = CGRect(x: frame.minX, y: frame.minY, width: max(minWidth, maxX - frame.minX), height: frame.height)

        case (.bottom, true):
            var minY = max(target.maxY + gap, bounds.minY)
            var height = frame.maxY - minY
            if height < minHeight {
                height = minHeight
                minY = frame.maxY - minHeight
            }
            frame = CGRect(x: frame.minX, y: minY, width: frame.width, height: height)

        case (.bottom, false):
            let maxY = min(target.maxY, bounds.maxY)
            frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(minHeight, maxY - frame.minY))

        case (.top, true):
            var minY = max(target.minY, bounds.minY)
            var height = frame.maxY - minY
            if height < minHeight {
                height = minHeight
                minY = frame.maxY - minHeight
            }
            frame = CGRect(x: frame.minX, y: minY, width: frame.width, height: height)

        case (.top, false):
            let maxY = min(target.minY - gap, bounds.maxY)
            frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(minHeight, maxY - frame.minY))
        }

        return frame
    }

    // MARK: - Horizontal axis (leading/trailing edges)

    private static func adjustHorizontal(
        original: CGRect,
        target: CGRect,
        neighbors: [Neighbor],
        frames: inout [CGWindowID: CGRect],
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat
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
                bounds: bounds,
                tolerance: tolerance,
                gap: gap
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
                bounds: bounds,
                tolerance: tolerance,
                gap: gap
            )
        }
    }

    // MARK: - Vertical axis (top/bottom edges; minY is treated as top, matching `Edge`)

    private static func adjustVertical(
        original: CGRect,
        target: CGRect,
        neighbors: [Neighbor],
        frames: inout [CGWindowID: CGRect],
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat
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
                bounds: bounds,
                tolerance: tolerance,
                gap: gap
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
                bounds: bounds,
                tolerance: tolerance,
                gap: gap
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
        bounds: CGRect,
        tolerance: CGFloat,
        gap: CGFloat
    ) {
        let candidates = connectedCandidates(
            candidatesOnLine(neighbors: neighbors, line: line, horizontal: horizontal, tolerance: tolerance),
            seedSpanMin: seedSpanMin,
            seedSpanMax: seedSpanMax,
            tolerance: tolerance
        )

        for candidate in candidates {
            guard candidate.neighbor.resizable, let frame = frames[candidate.neighbor.id] else { continue }

            // Resize in place, keeping the window's far edge fixed
            // Windows on the far side of the line keep the padding gap; windows sharing
            // the dragged window's own edge simply end on the line.
            let gapOnPositiveSide = isTrailing ? gap : 0
            let gapOnNegativeSide = isTrailing ? 0 : -gap

            if horizontal {
                let minWidth = max(candidate.neighbor.minimumSize.width, hardMinimumSize.width)
                if candidate.isPositive {
                    var minX = max(newLine + gapOnPositiveSide, bounds.minX)
                    var width = frame.maxX - minX
                    if width < minWidth {
                        width = minWidth
                        minX = frame.maxX - minWidth
                    }
                    frames[candidate.neighbor.id] = CGRect(x: minX, y: frame.minY, width: width, height: frame.height)
                } else {
                    let maxX = min(newLine + gapOnNegativeSide, bounds.maxX)
                    var width = maxX - frame.minX
                    if width < minWidth {
                        width = minWidth
                    }
                    frames[candidate.neighbor.id] = CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
                }
            } else {
                let minHeight = max(candidate.neighbor.minimumSize.height, hardMinimumSize.height)
                if candidate.isPositive {
                    var minY = max(newLine + gapOnPositiveSide, bounds.minY)
                    var height = frame.maxY - minY
                    if height < minHeight {
                        height = minHeight
                        minY = frame.maxY - minHeight
                    }
                    frames[candidate.neighbor.id] = CGRect(x: frame.minX, y: minY, width: frame.width, height: height)
                } else {
                    let maxY = min(newLine + gapOnNegativeSide, bounds.maxY)
                    var height = maxY - frame.minY
                    if height < minHeight {
                        height = minHeight
                    }
                    frames[candidate.neighbor.id] = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
                }
            }
        }
    }

    private static func candidatesOnLine(
        neighbors: [Neighbor],
        line: CGFloat,
        horizontal: Bool,
        tolerance: CGFloat
    ) -> [LineCandidate] {
        neighbors.compactMap { neighbor in
            let nearMin = horizontal ? neighbor.frame.minX : neighbor.frame.minY
            let nearMax = horizontal ? neighbor.frame.maxX : neighbor.frame.maxY
            let spanMin = horizontal ? neighbor.frame.minY : neighbor.frame.minX
            let spanMax = horizontal ? neighbor.frame.maxY : neighbor.frame.maxX

            if abs(nearMin - line) <= tolerance {
                return LineCandidate(neighbor: neighbor, isPositive: true, spanMin: spanMin, spanMax: spanMax)
            }

            if abs(nearMax - line) <= tolerance {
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
        tolerance: CGFloat
    ) -> [LineCandidate] {
        guard !candidates.isEmpty else { return [] }

        var included = Set<Int>()
        var queue: [Int] = []

        // Seed with windows that actually overlap the resized window along the line; windows
        // that merely touch it at a corner are picked up by the chain below instead.
        for (index, candidate) in candidates.enumerated()
            where perpendicularOverlap(candidate.spanMin, candidate.spanMax, seedSpanMin, seedSpanMax) > 0 {
            included.insert(index)
            queue.append(index)
        }

        while let index = queue.popLast() {
            let current = candidates[index]
            for (otherIndex, other) in candidates.enumerated() where !included.contains(otherIndex) {
                if spansConnect(current.spanMin, current.spanMax, other.spanMin, other.spanMax, tolerance) {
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
