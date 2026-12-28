//
//  AdjacentEdgeMathTests.swift
//  LoopTests
//

import CoreGraphics
@testable import Loop
import SwiftUI
import Testing

struct AdjacentEdgeMathTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    private func neighbor(
        _ id: CGWindowID,
        _ frame: CGRect,
        minimumSize: CGSize = .zero,
        resizable: Bool = true,
        anchorFrame: CGRect? = nil
    ) -> AdjacentEdgeMath.Neighbor {
        AdjacentEdgeMath.Neighbor(
            id: id,
            frame: frame,
            minimumSize: minimumSize,
            resizable: resizable,
            anchorFrame: anchorFrame
        )
    }

    private func adjustments(
        original: CGRect,
        target: CGRect,
        neighbors: [AdjacentEdgeMath.Neighbor],
        tolerance: CGFloat = 10
    ) -> [AdjacentEdgeMath.Adjustment] {
        // Frame-only view: edge reporting is covered by the dedicated tests below
        AdjacentEdgeMath.adjustments(
            original: original,
            target: target,
            neighbors: neighbors,
            bounds: bounds,
            tolerance: tolerance
        ).map { .init(id: $0.id, frame: $0.frame) }
    }

    // MARK: - Horizontal axis

    @Test func resizeModeGrowingRightShrinksFlushNeighbor() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 1120, height: 600))

        let result = adjustments(original: a, target: target, neighbors: [b])

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1000, y: 0, width: 920, height: 600))])
    }

    @Test func resizeModeShrinkingRightGrowsFlushNeighbor() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 600, height: 600)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 1120, height: 600))

        let result = adjustments(original: a, target: target, neighbors: [b])

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 600, y: 0, width: 1320, height: 600))])
    }

    @Test func resizeModeLeadingEdgeMovesLeftNeighbor() {
        let a = CGRect(x: 800, y: 0, width: 800, height: 600)
        let target = CGRect(x: 1000, y: 0, width: 600, height: 600)
        let b = neighbor(2, CGRect(x: 0, y: 0, width: 800, height: 600))

        let result = adjustments(original: a, target: target, neighbors: [b])

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 600))])
    }

    @Test func noCouplingWhenGapExceedsTolerance() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 820, y: 0, width: 1100, height: 600)) // 20pt gap

        #expect(adjustments(original: a, target: target, neighbors: [b]).isEmpty)
    }

    @Test func noCouplingForCornerOnlyContact() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        // Only touches A at the corner: the shared border segments don't overlap
        let b = neighbor(2, CGRect(x: 800, y: 600, width: 1120, height: 480))

        #expect(adjustments(original: a, target: target, neighbors: [b]).isEmpty)
    }

    @Test func flushWithinToleranceCouples() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 804, y: 0, width: 1116, height: 600)) // 4pt gap, within tolerance

        let result = adjustments(original: a, target: target, neighbors: [b])

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1000, y: 0, width: 920, height: 600))])
    }

    @Test func resizeModeClampsAtNeighborMinimumSize() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1400, height: 600)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 900, height: 600), minimumSize: CGSize(width: 400, height: 100))

        let result = adjustments(original: a, target: target, neighbors: [b])

        // Would be 300pt wide, clamped to the 400pt minimum, far edge fixed at 1700
        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1300, y: 0, width: 400, height: 600))])
    }

    @Test func resizeModeSkipsNonResizableNeighbor() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 1120, height: 600), resizable: false)

        #expect(adjustments(original: a, target: target, neighbors: [b]).isEmpty)
    }

    // MARK: - Vertical

    @Test func resizeModeGrowingDownShrinksWindowBelow() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 500)
        let target = CGRect(x: 0, y: 0, width: 800, height: 700)
        let b = neighbor(2, CGRect(x: 0, y: 500, width: 800, height: 580))

        let result = adjustments(original: a, target: target, neighbors: [b])

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 0, y: 700, width: 800, height: 380))])
    }

    @Test func resizeModeHandlesBothAxesAtOnce() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 500)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let right = neighbor(2, CGRect(x: 800, y: 0, width: 1120, height: 1080))
        let below = neighbor(3, CGRect(x: 0, y: 500, width: 800, height: 580))

        let result = adjustments(original: a, target: target, neighbors: [right, below])

        // The window below shares the vertical line at x = 800 as well, so its right edge
        // follows the same divider in addition to the horizontal one
        #expect(result == [
            AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1000, y: 0, width: 920, height: 1080)),
            AdjacentEdgeMath.Adjustment(id: 3, frame: CGRect(x: 0, y: 700, width: 1000, height: 380))
        ])
    }

    // MARK: - Misc

    @Test func noMovementReturnsNothing() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 1120, height: 600))

        #expect(adjustments(original: a, target: a, neighbors: [b]).isEmpty)
    }

    // MARK: - Resize detection (live drags)

    @Test func movingAWindowIsNotAResize() {
        let original = CGRect(x: 100, y: 100, width: 400, height: 300)
        let moved = CGRect(x: 160, y: 140, width: 400, height: 300)

        #expect(!AdjacentEdgeMath.isResize(from: original, to: moved))
    }

    @Test func draggingAnEdgeIsAResize() {
        let original = CGRect(x: 100, y: 100, width: 400, height: 300)
        let grown = CGRect(x: 100, y: 100, width: 500, height: 300)
        let shrunkFromLeft = CGRect(x: 140, y: 100, width: 360, height: 300)
        let corner = CGRect(x: 140, y: 100, width: 360, height: 340)

        #expect(AdjacentEdgeMath.isResize(from: original, to: grown))
        #expect(AdjacentEdgeMath.isResize(from: original, to: shrunkFromLeft))
        #expect(AdjacentEdgeMath.isResize(from: original, to: corner))
    }

    @Test func unchangedFrameIsNotAResize() {
        let frame = CGRect(x: 100, y: 100, width: 400, height: 300)

        #expect(!AdjacentEdgeMath.isResize(from: frame, to: frame))
    }

    // MARK: - Padding gap is preserved

    @Test func resizeModeKeepsThePaddingGap() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        // With 10pt window padding, the neighbor's leading edge sits 10pt past A's edge
        let b = neighbor(2, CGRect(x: 810, y: 0, width: 900, height: 600))

        let result = AdjacentEdgeMath.adjustments(
            original: a,
            target: target,
            neighbors: [b],
            bounds: bounds,
            tolerance: 16,
            gap: 10
        )

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1010, y: 0, width: 700, height: 600), edge: .trailing, isPositive: true)])
    }

    @Test func leadingEdgeKeepsThePaddingGap() {
        let a = CGRect(x: 800, y: 0, width: 800, height: 600)
        let target = CGRect(x: 1000, y: 0, width: 600, height: 600)
        let left = neighbor(2, CGRect(x: 0, y: 0, width: 790, height: 600)) // 10pt gap

        let result = AdjacentEdgeMath.adjustments(
            original: a,
            target: target,
            neighbors: [left],
            bounds: bounds,
            tolerance: 16,
            gap: 10
        )

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 0, y: 0, width: 990, height: 600), edge: .leading, isPositive: false)])
    }

    @Test func neighborEdgeIsTheSideFacingTheSharedBorder() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)

        #expect(AdjacentEdgeMath.Adjustment(id: 2, frame: frame, edge: .trailing, isPositive: true).neighborEdge == .leading)
        #expect(AdjacentEdgeMath.Adjustment(id: 2, frame: frame, edge: .leading, isPositive: false).neighborEdge == .trailing)
        #expect(AdjacentEdgeMath.Adjustment(id: 2, frame: frame, edge: .bottom, isPositive: true).neighborEdge == .top)
        #expect(AdjacentEdgeMath.Adjustment(id: 2, frame: frame, edge: .top, isPositive: false).neighborEdge == .bottom)
        #expect(AdjacentEdgeMath.Adjustment(id: 2, frame: frame).neighborEdge == nil)
    }

    // MARK: - Final snap after a drag

    @Test func snappedFrameClosesAnyGap() {
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        // 40pt past the padded target: what an abrupt stop can leave behind
        let b = neighbor(2, CGRect(x: 1040, y: 0, width: 880, height: 600))

        let result = AdjacentEdgeMath.snappedFrame(
            for: b,
            target: target,
            edge: .trailing,
            isPositive: true,
            gap: 10,
            bounds: bounds
        )

        #expect(result == CGRect(x: 1010, y: 0, width: 910, height: 600))
    }

    @Test func snappedFrameKeepsSameSideWindowOnTheLine() {
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 0, y: 590, width: 900, height: 300))

        let result = AdjacentEdgeMath.snappedFrame(
            for: b,
            target: target,
            edge: .trailing,
            isPositive: false,
            gap: 10,
            bounds: bounds
        )

        #expect(result == CGRect(x: 0, y: 590, width: 1000, height: 300))
    }

    @Test func snappedFrameAppliesTheGapOnTheFarSide() {
        let target = CGRect(x: 500, y: 0, width: 1420, height: 600)
        let b = neighbor(2, CGRect(x: 0, y: 0, width: 480, height: 600))

        let result = AdjacentEdgeMath.snappedFrame(
            for: b,
            target: target,
            edge: .leading,
            isPositive: false,
            gap: 10,
            bounds: bounds
        )

        #expect(result == CGRect(x: 0, y: 0, width: 490, height: 600))
    }

    @Test func snappedFrameRespectsMinimumSize() {
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 1010, y: 0, width: 410, height: 600), minimumSize: CGSize(width: 400, height: 100))

        let result = AdjacentEdgeMath.snappedFrame(
            for: b,
            target: CGRect(x: 0, y: 0, width: 1400, height: 600),
            edge: .trailing,
            isPositive: true,
            gap: 10,
            bounds: bounds
        )

        // Would be 100pt wide; clamped to the 400pt minimum with its far edge fixed
        #expect(result == CGRect(x: 1020, y: 0, width: 400, height: 600))
    }

    // MARK: - Far-edge anchoring

    @Test func clampedFollowerKeepsItsMouseDownFarEdge() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1400, height: 600)
        // The app rejected the requested size and left the live far edge too far right
        let b = neighbor(
            2,
            CGRect(x: 800, y: 0, width: 900, height: 600),
            minimumSize: CGSize(width: 400, height: 100),
            anchorFrame: CGRect(x: 800, y: 0, width: 800, height: 600)
        )

        let result = adjustments(original: a, target: target, neighbors: [b])

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1200, y: 0, width: 400, height: 600))])
    }

    @Test func acceptedSizeIsReanchoredToTheMouseDownFarEdge() {
        let applied = CGRect(x: 1400, y: 0, width: 500, height: 600)
        let anchor = CGRect(x: 800, y: 0, width: 800, height: 600)

        #expect(AdjacentEdgeMath.preservingFarEdge(
            applied,
            anchorFrame: anchor,
            edge: .trailing,
            isPositive: true
        ) == CGRect(x: 1100, y: 0, width: 500, height: 600))

        #expect(AdjacentEdgeMath.preservingFarEdge(
            applied,
            anchorFrame: anchor,
            edge: .leading,
            isPositive: false
        ) == CGRect(x: 800, y: 0, width: 500, height: 600))
    }

    // MARK: - Matched edge reporting

    @Test func adjustmentReportsTheMatchedEdge() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 1120, height: 600))

        let result = AdjacentEdgeMath.adjustments(original: a, target: target, neighbors: [b], bounds: bounds, tolerance: 10)

        #expect(result.count == 1)
        #expect(result[0].edge == .trailing)
        #expect(result[0].isPositive == true)
    }

    @Test func clampedNeighborStillReportsTheMatchedEdge() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1400, height: 600)
        // Clamped to its 400pt minimum, so the resulting frame is not at the target line —
        // the matched edge must still be reported, before clamping
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 900, height: 600), minimumSize: CGSize(width: 400, height: 100))

        let result = AdjacentEdgeMath.adjustments(original: a, target: target, neighbors: [b], bounds: bounds, tolerance: 10)

        #expect(result.count == 1)
        #expect(result[0].frame == CGRect(x: 1300, y: 0, width: 400, height: 600))
        #expect(result[0].edge == .trailing)
        #expect(result[0].isPositive == true)
    }

    // MARK: - Padding gap matching

    @Test func paddedNeighborCouplesAtThePaddingDistance() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)

        // Exactly one padding gap away from the border: couples and keeps the gap
        let padded = neighbor(2, CGRect(x: 840, y: 0, width: 1080, height: 600))
        let result = AdjacentEdgeMath.adjustments(
            original: a,
            target: target,
            neighbors: [padded],
            bounds: bounds,
            tolerance: 10,
            gap: 40
        )

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 1040, y: 0, width: 880, height: 600), edge: .trailing, isPositive: true)])
    }

    @Test func windowBetweenFlushAndPaddingDistanceDoesNotCouple() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)

        // 22pt away with 40pt padding: neither flush nor at the padding distance
        let inBetween = neighbor(3, CGRect(x: 822, y: 0, width: 1098, height: 600))

        #expect(AdjacentEdgeMath.adjustments(original: a, target: target, neighbors: [inBetween], bounds: bounds, tolerance: 10, gap: 40).isEmpty)
    }

    // MARK: - Aligned edges (drag path)

    @Test func alignedTopEdgeCouplesSideBySideWindow() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 100, width: 800, height: 500)
        // Side by side, tops aligned: B's top edge follows A's
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 800, height: 600))

        let result = AdjacentEdgeMath.adjustments(
            original: a,
            target: target,
            neighbors: [b],
            bounds: bounds,
            tolerance: 10,
            gap: 0,
            includeAlignedEdges: true
        )

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 800, y: 100, width: 800, height: 500), edge: .top, isPositive: true)])
    }

    @Test func alignedBottomEdgeCouplesSideBySideWindow() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 800, height: 700)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 800, height: 600))

        let result = AdjacentEdgeMath.adjustments(
            original: a,
            target: target,
            neighbors: [b],
            bounds: bounds,
            tolerance: 10,
            gap: 0,
            includeAlignedEdges: true
        )

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 800, y: 0, width: 800, height: 700), edge: .bottom, isPositive: false)])
    }

    @Test func alignedEdgesAreIgnoredByDefault() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 100, width: 800, height: 500)
        let b = neighbor(2, CGRect(x: 800, y: 0, width: 800, height: 600))

        #expect(AdjacentEdgeMath.adjustments(original: a, target: target, neighbors: [b], bounds: bounds, tolerance: 10, gap: 0).isEmpty)
    }

    @Test func cornerOnlyContactStillDoesNotCoupleForAlignedEdges() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 0, width: 1000, height: 600)
        // B's leading edge sits on A's trailing line, but B is below A: a perpendicular
        // edge touching at a corner, not an aligned edge
        let b = neighbor(2, CGRect(x: 800, y: 600, width: 1120, height: 480))

        #expect(AdjacentEdgeMath.adjustments(original: a, target: target, neighbors: [b], bounds: bounds, tolerance: 10, gap: 0, includeAlignedEdges: true).isEmpty)
    }

    @Test func alignedTopEdgeCouplesAcrossThePaddingGap() {
        let a = CGRect(x: 0, y: 0, width: 800, height: 600)
        let target = CGRect(x: 0, y: 100, width: 800, height: 500)
        // 40pt to the right (one padding gap), tops aligned
        let b = neighbor(2, CGRect(x: 840, y: 0, width: 760, height: 600))

        let result = AdjacentEdgeMath.adjustments(
            original: a,
            target: target,
            neighbors: [b],
            bounds: bounds,
            tolerance: 10,
            gap: 40,
            includeAlignedEdges: true
        )

        #expect(result == [AdjacentEdgeMath.Adjustment(id: 2, frame: CGRect(x: 840, y: 100, width: 760, height: 500), edge: .top, isPositive: true)])
    }
}
