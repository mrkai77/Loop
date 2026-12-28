//
//  AdjacentWindowCoupling.swift
//  Loop
//
//  Applies adjacent-edge coupled resizing: when a resize moves an edge of the target window
//  that is flush with another window, that neighbor's shared border moves along too.
//  The geometry itself lives in `AdjacentEdgeMath` (pure, unit-tested); this file is the
//  window-list / AX glue.
//

import AppKit
import CoreGraphics
import Defaults
import Scribe
import SwiftUI

extension AdjacentWindowCoupling {
    /// Whether the user's trigger key is currently held down. Used to suspend coupling while
    /// dragging, so a single window can be resized without disturbing its neighbors.
    /// Each trigger key is checked against the live HID state, so non-modifier trigger keys
    /// are handled too. With side-dependent trigger keys disabled, either side's modifier
    /// counts as held — the same normalization `KeybindTrigger` applies via `normalizedKeys`.
    static var isTriggerKeyHeld: Bool {
        let triggerKeys = Defaults[.triggerKey]
        let trigger = KeybindResolver.TriggerConfiguration(
            keys: triggerKeys,
            isSideDependent: Defaults[.sideDependentTriggerKey]
        )
        guard !trigger.normalizedKeys.isEmpty else {
            return false
        }

        return triggerKeys.allSatisfy { key in
            let candidates = trigger.isSideDependent ? [key] : [key, key.oppositeSideModifier]
            return candidates.contains { CGEventSource.keyState(.hidSystemState, key: $0) }
        }
    }
}

@Loggable(style: .static)
enum AdjacentWindowCoupling {
    /// One snapshot of the on-screen windows, taken before a resize or drag starts so that
    /// coupling decisions use the layout the change started from, not the one it produced.
    struct WindowScan {
        let allWindows: [Window]
        let windowByID: [CGWindowID: Window]
        let frames: [CGWindowID: CGRect]
        /// Windows with at least one visible border, per `WindowOcclusion`.
        let visibleIDs: Set<CGWindowID>
        /// Stacking order used to decide whether a shared border is visible.
        let occlusion: WindowOcclusion.Snapshot
    }

    /// Lists the windows coupling may consider. Loop's own windows, excluded apps and
    /// stashed windows are left out: moving a stashed window would be discarded by the next
    /// hide/reveal, since `StashManager` keeps its own frame for it.
    ///
    /// Geometry (frames, occlusion) comes from the window server — no AX reads. `Window`
    /// objects, which do need AX, are only built for windows intersecting `region`; pass nil
    /// to build every eligible window (the drag tracker needs the full list, since a drag
    /// can move towards windows that were not flush when it started).
    /// - Parameters:
    ///   - stashedIDs: IDs from `StashManager`; stashed windows never take part.
    ///   - region: Optional geometry pre-filter for the windows to build.
    static func scanWindows(stashedIDs: Set<CGWindowID>, region: CGRect? = nil) -> WindowScan {
        let eligible = WindowUtility.serverWindows().filter {
            !$0.isOwn && !$0.isExcluded && !stashedIDs.contains($0.id)
        }
        let frames = Dictionary(
            eligible.map { ($0.id, $0.frame) },
            uniquingKeysWith: { first, _ in first }
        )

        // AX is only paid for windows that can take part: those intersecting the region
        // (or every eligible window when no region is given).
        let candidates = region.map { region in eligible.filter { $0.frame.intersects(region) } } ?? eligible
        let allWindows = candidates.compactMap { try? Window.fromWindowInfo($0.info) }
        let windowByID = Dictionary(uniqueKeysWithValues: allWindows.map { ($0.cgWindowID, $0) })

        // Only windows that resolved through AX may occlude another window. An app-level
        // probe is not enough: a stale server entry for an app with another accessible
        // window must not hide the real window.
        let candidateIDs = Set(candidates.map(\.id))
        var resolvedIDs = Set(windowByID.keys)
        if region != nil {
            // Preserve occlusion from outside the region without resolving unrelated windows.
            for serverWindow in eligible where !candidateIDs.contains(serverWindow.id) {
                let overlapsCandidate = allWindows.contains { built in
                    serverWindow.frame.intersects(frames[built.cgWindowID] ?? built.frame)
                }
                guard overlapsCandidate,
                      let resolved = try? Window.fromWindowInfo(serverWindow.info),
                      resolved.cgWindowID == serverWindow.id
                else { continue }
                resolvedIDs.insert(serverWindow.id)
            }
        }
        let occlusion = WindowOcclusion.snapshot(
            frontToBack: eligible.map { (id: $0.id, frame: $0.frame) },
            resolvedIDs: resolvedIDs
        )
        let visibleIDs = Set(allWindows.compactMap { candidate -> CGWindowID? in
            guard let frame = frames[candidate.cgWindowID],
                  !occlusion.isCovered(id: candidate.cgWindowID, frame: frame)
            else {
                return nil
            }
            return candidate.cgWindowID
        })

        return WindowScan(
            allWindows: allWindows,
            windowByID: windowByID,
            frames: frames,
            visibleIDs: visibleIDs,
            occlusion: occlusion
        )
    }

    /// The distance Loop's inner padding keeps between two tiled windows at a shared edge.
    static func effectiveGap(for screen: NSScreen?) -> CGFloat {
        guard let screen else {
            return 0
        }
        return max(0, PaddingConfiguration.getConfiguredPadding(for: screen).window)
    }

    /// Flush tolerance: how close two window edges must be to count as sharing a border.
    /// Matching is done around both expected positions (flush, and `padding.window` apart),
    /// so this stays the base threshold rather than growing with the padding — which is also
    /// why, unlike `effectiveGap(for:)`, it takes no screen.
    static func effectiveTolerance() -> CGFloat {
        Defaults[.adjacentEdgeThreshold]
    }

    /// Computes the new frames for windows whose border is flush with an edge of `window`
    /// that moved between `originalFrame` and `targetFrame`.
    /// - Returns: `(window, frame)` pairs to apply, empty when the setting is off or nothing is coupled.
    static func adjustments(
        window: Window,
        originalFrame: CGRect,
        targetFrame: CGRect,
        screen: NSScreen,
        bounds: CGRect,
        scan: WindowScan
    ) -> [(window: Window, frame: CGRect)] {
        guard Defaults[.resizeAdjacentWindows] else {
            return []
        }

        let neighbors: [AdjacentEdgeMath.Neighbor] = scan.allWindows.compactMap { candidate in
            guard candidate.cgWindowID != window.cgWindowID,
                  ScreenUtility.screenContaining(candidate) == screen
            else {
                return nil
            }

            guard let frame = scan.frames[candidate.cgWindowID],
                  frame.intersects(bounds),
                  // Only windows the user can see take part: anything with another window in
                  // front of it is left alone
                  scan.visibleIDs.contains(candidate.cgWindowID)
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
            tolerance: effectiveTolerance(),
            gap: effectiveGap(for: screen)
        )

        return adjustments.compactMap { adjustment in
            guard let neighbor = scan.windowByID[adjustment.id] else { return nil }
            // A hidden shared border must not move, even when most of the neighbor is visible
            if let edge = adjustment.neighborEdge,
               let frame = scan.frames[adjustment.id],
               scan.occlusion.isBorderCovered(
                   id: adjustment.id,
                   frame: frame,
                   edge: edge,
                   sharedWith: originalFrame
               ) {
                return nil
            }
            return (neighbor, adjustment.frame)
        }
    }

    /// Applies the coupled adjustments to the neighbor windows. A neighbor's initial frame is
    /// recorded *before* its first move and its post-move frame *after* each move, so undoing
    /// while the neighbor is the target steps back one coupled move at a time.
    static func apply(
        window: Window,
        originalFrame: CGRect,
        targetFrame: CGRect,
        screen: NSScreen,
        bounds: CGRect,
        scan: WindowScan
    ) async {
        let pairs = adjustments(
            window: window,
            originalFrame: originalFrame,
            targetFrame: targetFrame,
            screen: screen,
            bounds: bounds,
            scan: scan
        )
        guard !pairs.isEmpty else {
            return
        }

        for (neighbor, frame) in pairs {
            guard frame != neighbor.frame else { continue }

            let preMoveProperties = Window.ResolvedProperties(from: neighbor)
            await WindowRecords.shared.recordFirstIfNeeded(
                for: neighbor,
                resolvedProperties: preMoveProperties
            )

            await neighbor.setFrame(
                frame,
                placement: .init(bounds: bounds, willChangeScreens: false),
                resolvedProperties: preMoveProperties
            )

            // Record where the neighbor actually ended up (the app may clamp the size), so
            // undo restores the previous coupled frame instead of skipping one
            let postMoveProperties = Window.ResolvedProperties(updating: neighbor.frame, from: preMoveProperties)
            await WindowRecords.shared.recordCurrentFrame(
                for: neighbor,
                resolvedProperties: postMoveProperties,
                name: "autogenerated_record_adjacent_resize"
            )
            log.info("Coupled adjacent resize: moved \(neighbor) to \(frame)")
        }
    }
}
