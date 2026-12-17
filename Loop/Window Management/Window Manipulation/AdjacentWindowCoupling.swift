//
//  AdjacentWindowCoupling.swift
//  Loop
//
//  Applies adjacent-edge coupled resizing: when a resize moves an edge of the target window
//  that is flush with another window, that neighbor's shared border moves along too.
//  The geometry itself lives in `AdjacentEdgeMath` (pure, unit-tested); this file is the
//  window-list / AX glue.
//

import CoreGraphics
import Defaults
import Scribe
import SwiftUI

extension AdjacentWindowCoupling {
    /// Whether the user's trigger key is currently held down. Used to suspend coupling while
    /// dragging, so a single window can be resized without disturbing its neighbors.
    static var isTriggerKeyHeld: Bool {
        let triggerKeys = Defaults[.triggerKey]
        guard !triggerKeys.isEmpty else {
            return false
        }

        return triggerKeys.isSubset(of: CGEventSource.flagsState(.hidSystemState).keyCodes)
    }
}

@Loggable(style: .static)
enum AdjacentWindowCoupling {
    /// Flush tolerance: the configured threshold plus the window padding, because Loop keeps
    /// padded windows `padding.window` points apart at shared edges by design.
    /// The distance Loop's inner padding keeps between two tiled windows at a shared edge.
    static func effectiveGap(for screen: NSScreen?) -> CGFloat {
        guard let screen else {
            return 0
        }
        return max(0, PaddingConfiguration.getConfiguredPadding(for: screen).window)
    }

    static func effectiveTolerance(for screen: NSScreen?) -> CGFloat {
        let base = Defaults[.adjacentEdgeThreshold]
        guard let screen else {
            return base
        }

        return base + effectiveGap(for: screen)
    }

    /// Computes the new frames for windows whose border is flush with an edge of `window`
    /// that moved between `originalFrame` and `targetFrame`.
    /// - Returns: `(window, frame)` pairs to apply, empty when the setting is off or nothing is coupled.
    static func adjustments(
        window: Window,
        originalFrame: CGRect,
        targetFrame: CGRect,
        screen: NSScreen,
        bounds: CGRect
    ) -> [(window: Window, frame: CGRect)] {
        guard Defaults[.resizeAdjacentWindows] else {
            return []
        }

        let allWindows = WindowUtility.windowList()
        let windowByID = Dictionary(uniqueKeysWithValues: allWindows.map { ($0.cgWindowID, $0) })
        let frames = Dictionary(
            allWindows.map { ($0.cgWindowID, $0.frame) },
            uniquingKeysWith: { first, _ in first }
        )
        let occlusion = WindowOcclusion.snapshot(
            frontToBack: allWindows
                .filter { !$0.isOwnWindow }
                .map { (id: $0.cgWindowID, frame: frames[$0.cgWindowID] ?? $0.frame) }
        )

        let neighbors: [AdjacentEdgeMath.Neighbor] = allWindows.compactMap { candidate in
            guard candidate.cgWindowID != window.cgWindowID,
                  !candidate.isOwnWindow,
                  !candidate.isAppExcluded,
                  ScreenUtility.screenContaining(candidate) == screen
            else {
                return nil
            }

            guard let frame = frames[candidate.cgWindowID],
                  frame.intersects(bounds),
                  // Only windows the user can see take part: anything with another window in
                  // front of it is left alone
                  !occlusion.isCovered(id: candidate.cgWindowID, frame: frame)
            else {
                return nil
            }

            return AdjacentEdgeMath.Neighbor(
                id: candidate.cgWindowID,
                frame: frame,
                minimumSize: candidate.minimumSize ?? .zero,
                resizable: candidate.isResizable
            )
        }

        let adjustments = AdjacentEdgeMath.adjustments(
            original: originalFrame,
            target: targetFrame,
            neighbors: neighbors,
            bounds: bounds,
            tolerance: effectiveTolerance(for: screen),
            gap: effectiveGap(for: screen)
        )

        return adjustments.compactMap { adjustment in
            guard let neighbor = windowByID[adjustment.id] else { return nil }
            return (neighbor, adjustment.frame)
        }
    }

    /// Applies the coupled adjustments to the neighbor windows. Each neighbor is recorded in
    /// `WindowRecords` *before* moving, so undoing while the neighbor is the target restores it.
    static func apply(
        window: Window,
        originalFrame: CGRect,
        targetFrame: CGRect,
        screen: NSScreen,
        bounds: CGRect,
        action: WindowAction
    ) async {
        let pairs = adjustments(
            window: window,
            originalFrame: originalFrame,
            targetFrame: targetFrame,
            screen: screen,
            bounds: bounds
        )
        guard !pairs.isEmpty else {
            return
        }

        for (neighbor, frame) in pairs {
            guard frame != neighbor.frame else { continue }

            let preMoveProperties = Window.ResolvedProperties(from: neighbor)
            await WindowRecords.shared.record(neighbor, resolvedProperties: preMoveProperties, action)

            await neighbor.setFrame(
                frame,
                placement: .init(bounds: bounds, willChangeScreens: false),
                resolvedProperties: preMoveProperties
            )
            log.info("Coupled adjacent resize: moved \(neighbor) to \(frame)")
        }
    }
}
