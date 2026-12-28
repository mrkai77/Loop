//
//  WindowOcclusionTests.swift
//  LoopTests
//

import CoreGraphics
@testable import Loop
import SwiftUI
import Testing

struct WindowOcclusionTests {
    private func window(_ id: CGWindowID, _ frame: CGRect) -> WindowOcclusion.LayeredWindow {
        WindowOcclusion.LayeredWindow(id: id, frame: frame)
    }

    private func snapshot(_ frontToBack: [WindowOcclusion.LayeredWindow]) -> WindowOcclusion.Snapshot {
        WindowOcclusion.Snapshot(frontToBack: frontToBack)
    }

    private let left = CGRect(x: 0, y: 0, width: 800, height: 600)
    private let right = CGRect(x: 800, y: 0, width: 800, height: 600)

    // MARK: - No overlap

    @Test func flushNeighborsDoNotCoverEachOther() {
        let order = snapshot([window(1, left), window(2, right)])

        #expect(!order.isCovered(id: 1, frame: left))
        #expect(!order.isCovered(id: 2, frame: right))
    }

    @Test func paddedNeighborsDoNotCoverEachOther() {
        let paddedLeft = left
        let paddedRight = CGRect(x: 810, y: 0, width: 790, height: 600)
        let order = snapshot([window(1, paddedLeft), window(2, paddedRight)])

        #expect(!order.isCovered(id: 1, frame: paddedLeft))
        #expect(!order.isCovered(id: 2, frame: paddedRight))
    }

    @Test func cornerContactDoesNotCover() {
        let below = CGRect(x: 800, y: 600, width: 800, height: 600)
        let order = snapshot([window(2, below), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
    }

    @Test func roundingSliverIsNotCovering() {
        // The window server's bounds and the Accessibility frame can differ by a fraction of
        // a point; that must not count as an overlap
        let almost = CGRect(x: 799.5, y: 0, width: 800, height: 600)
        let order = snapshot([window(3, almost), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
    }

    // MARK: - Overlap

    @Test func mostlyCoveredWindowStaysVisibleThroughItsBorder() {
        // The overlay hides most of the window, but its trailing border is still visible
        let overlay = CGRect(x: 0, y: 0, width: 700, height: 600)
        let order = snapshot([window(3, overlay), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
        #expect(!order.isCovered(id: 3, frame: overlay))
    }

    @Test func partialOverlapDoesNotCover() {
        // A window tucked behind a smaller one stays a candidate: most of it is visible
        let overlay = CGRect(x: 400, y: 200, width: 600, height: 400)
        let order = snapshot([window(3, overlay), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
    }

    @Test func sliverDoesNotCover() {
        let sliver = CGRect(x: 0, y: 0, width: 40, height: 600)
        let order = snapshot([window(3, sliver), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
    }

    @Test func windowInsideAnotherIsCovered() {
        let fullscreen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let order = snapshot([window(3, fullscreen), window(1, left)])

        #expect(order.isCovered(id: 1, frame: left))
    }

    @Test func windowsBehindDoNotCover() {
        let behind = CGRect(x: 400, y: 200, width: 600, height: 400)
        let order = snapshot([window(1, left), window(3, behind)])

        #expect(!order.isCovered(id: 1, frame: left))
        // Most of `behind` is covered, but its trailing border is still visible
        #expect(!order.isCovered(id: 3, frame: behind))
    }

    @Test func duplicateOfTheSameWindowDoesNotCover() {
        // The same window ID listed twice is one window, not something covering itself
        let order = snapshot([window(1, left), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
    }

    @Test func differentWindowAtTheSamePlaceCovers() {
        // Two different windows stacked at the same spot (common with Loop tiling): the one
        // behind is hidden and must not be treated as visible
        let order = snapshot([window(3, left), window(1, left)])

        #expect(order.isCovered(id: 1, frame: left))
        #expect(!order.isCovered(id: 3, frame: left))
    }

    @Test func unresolvedDuplicateDoesNotCoverResolvedWindow() {
        let order = WindowOcclusion.snapshot(
            frontToBack: [
                (id: 74, frame: left),
                (id: 33, frame: left),
                (id: 122, frame: right),
            ],
            resolvedIDs: [33, 122]
        )

        #expect(order.frontToBack.map(\.id) == [33, 122])
        #expect(!order.isCovered(id: 33, frame: left))
    }

    // MARK: - Shared border

    @Test func hiddenSharedBorderIsCoveredEvenWhenMostOfTheWindowIsVisible() {
        // The overlay hides 40% of the window, but all of its leading border
        let overlay = CGRect(x: 0, y: 0, width: 320, height: 600)
        let order = snapshot([window(3, overlay), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
        #expect(order.isBorderCovered(
            id: 1,
            frame: left,
            edge: .leading,
            sharedWith: CGRect(x: -800, y: 0, width: 800, height: 600)
        ))
    }

    @Test func coveredBorderIsChosenIndependentlyOfTheOtherBorders() {
        // The overlay crosses the trailing border but leaves the leading one visible
        let overlay = CGRect(x: 400, y: 200, width: 600, height: 400)
        let order = snapshot([window(3, overlay), window(1, left)])

        #expect(!order.isCovered(id: 1, frame: left))
        #expect(!order.isBorderCovered(
            id: 1,
            frame: left,
            edge: .leading,
            sharedWith: CGRect(x: -800, y: 0, width: 800, height: 600)
        ))
        #expect(order.isBorderCovered(id: 1, frame: left, edge: .trailing, sharedWith: right))
    }

    @Test func roundingSliverDoesNotCoverTheSharedBorder() {
        let almost = CGRect(x: 799.5, y: 0, width: 800, height: 600)
        let order = snapshot([window(3, almost), window(1, left)])

        #expect(!order.isBorderCovered(id: 1, frame: left, edge: .trailing, sharedWith: right))
    }

    @Test func borderCoverLessThanHalfTheSharedSpanDoesNotCount() {
        // The overlay crosses the trailing border, but only along 40% of the shared span
        let overlay = CGRect(x: 750, y: 0, width: 100, height: 240)
        let order = snapshot([window(3, overlay), window(1, left)])

        #expect(!order.isBorderCovered(id: 1, frame: left, edge: .trailing, sharedWith: right))
    }

    // MARK: - Unknown windows

    @Test func windowMissingFromTheListIsNotCovered() {
        let order = snapshot([window(3, CGRect(x: 0, y: 0, width: 1920, height: 1080))])

        // Without a stacking position there is nothing to compare against, so a window the
        // window server did not list is kept rather than silently dropped
        #expect(!order.isCovered(id: 1, frame: left))
    }

    @Test func snapshotKeepsTheOrderItIsGiven() {
        let order = WindowOcclusion.snapshot(frontToBack: [(id: 3, frame: left), (id: 1, frame: left)])

        #expect(order.frontToBack.map(\.id) == [3, 1])
        #expect(!order.isEmpty)
    }

    @Test func emptySnapshotCoversNothing() {
        #expect(!WindowOcclusion.Snapshot.empty.isCovered(id: 1, frame: left))
        #expect(WindowOcclusion.Snapshot.empty.isEmpty)
    }
}
