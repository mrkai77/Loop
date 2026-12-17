//
//  AdjacentResizeTracker.swift
//  Loop
//
//  Follows a window drag and, when the dragged window is resized by its own app
//  (dragging an edge or corner, which Loop does not control), moves the shared
//  borders of adjacent windows along with it.
//

import Defaults
import Scribe
import SwiftUI

/// Live counterpart of `AdjacentWindowCoupling` for native resize drags.
///
/// Loop does not own the resize that happens when the user drags a window's edge: the app
/// resizes its own window. This tracker polls the frames of the window under the cursor (and
/// the windows flush with it) while a drag is in progress, detects which one is being
/// resized, and applies the same adjacent-edge adjustments used for Loop's own actions.
@Loggable
final class AdjacentResizeTracker {
    private struct Tracked {
        let window: Window
        var frame: CGRect
    }

    /// How a neighbor was coupled during this drag, so the final position can be restored
    /// exactly even if the last delta arrived faster than the polling loop.
    private struct EdgeConstraint: Hashable {
        let neighborID: CGWindowID
        let edge: AdjacentEdgeMath.CoupledEdge
        let isPositive: Bool
    }

    private var tracked: [Tracked] = []
    private var neighbors: [(window: Window, neighbor: AdjacentEdgeMath.Neighbor)] = []
    private var constraints: [CGWindowID: Set<EdgeConstraint>] = [:]
    /// Windows this drag has already moved. They must never be mistaken for the window the
    /// user is dragging when an app clamps or animates our write.
    private var adjustedIDs: Set<CGWindowID> = []
    /// Which edges of each tracked window sat under the cursor at mouse-down. Only those
    /// edges count as being dragged, which keeps clicks in the middle of a window from ever
    /// being treated as an edge resize.
    private var anchoredEdges: [CGWindowID: Set<AdjacentEdgeMath.CoupledEdge>] = [:]
    private let screen: NSScreen
    private let bounds: CGRect
    private let tolerance: CGFloat
    private let gap: CGFloat
    private var lastTick: CFAbsoluteTime = 0
    /// Last frame written for each follower, so a clamped window is not rewritten every tick.
    private var lastFollowerTargets: [CGWindowID: CGRect] = [:]
    /// Whether an actual resize has been seen, so a click near an edge doesn't paint a border
    private var resizeDetected = false
    /// The window whose edge the user grabbed; its border is kept in sync with the app.
    private var masterID: CGWindowID?
    private var indicatorRefreshTask: Task<(), Never>?

    /// Minimum time between two updates, so a fast drag can't flood the AX API.
    private static let tickInterval: CFAbsoluteTime = 1.0 / 30.0

    /// Holding the trigger key suspends coupling, so a single window can be resized
    /// freely without disturbing its neighbors.
    private static var isBypassed: Bool {
        AdjacentWindowCoupling.isTriggerKeyHeld
    }

    /// Extra distance (in points) from a window edge that still counts as grabbing it, on
    /// top of half the padding gap.
    static let edgeSlop: CGFloat = 10

    /// - Parameters:
    ///   - window: The window under the cursor at mouse-down, when one could be resolved.
    ///   - cursor: The cursor position at mouse-down, in Loop's flipped screen space.
    init?(window: Window?, cursor: CGPoint) {
        guard Defaults[.resizeAdjacentWindows] else { return nil }

        guard let screen = window.flatMap(ScreenUtility.screenContaining)
            ?? NSScreen.screenWithMouse
            ?? NSScreen.main
        else {
            return nil
        }

        self.screen = screen
        self.bounds = screen.cgSafeScreenFrame
        self.tolerance = AdjacentWindowCoupling.effectiveTolerance(for: screen)
        self.gap = AdjacentWindowCoupling.effectiveGap(for: screen)

        let allWindows = WindowUtility.windowList()
        let windowByID = Dictionary(uniqueKeysWithValues: allWindows.map { ($0.cgWindowID, $0) })
        let slop = Self.edgeSlop + gap / 2

        // Anything with another window in front of it is left out of the selection: only
        // borders the user can actually see may be grabbed or moved along
        let frames = Dictionary(
            allWindows.map { ($0.cgWindowID, $0.frame) },
            uniquingKeysWith: { first, _ in first }
        )
        // Stacking order as the window server reports it, restricted to the windows Loop can
        // see (and skipping Loop's own overlays, which sit on top of everything)
        let occlusion = WindowOcclusion.snapshot(
            frontToBack: allWindows
                .filter { !$0.isOwnWindow }
                .map { (id: $0.cgWindowID, frame: frames[$0.cgWindowID] ?? $0.frame) }
        )
        let visibleIDs = Set(allWindows.compactMap { candidate -> CGWindowID? in
            guard let frame = frames[candidate.cgWindowID],
                  !occlusion.isCovered(id: candidate.cgWindowID, frame: frame)
            else {
                return nil
            }

            return candidate.cgWindowID
        })

        // A click in the middle of a window is a move, not an edge drag: bail out before
        // enumerating every window.
        if let window,
           !window.isOwnWindow,
           !window.isAppExcluded,
           Self.edges(of: window.frame, near: cursor, slop: slop).isEmpty {
            return nil
        }

        // Seed with the clicked window, or with whatever edge happens to sit under the
        // cursor when the click landed just outside every window.
        // The clicked window always counts — clicking it is intent — but every window found
        // by scanning has to be in the foreground to be picked.
        var seeds: [Window] = []
        if let window, !window.isOwnWindow, !window.isAppExcluded {
            seeds = [window]
        } else {
            seeds = allWindows.filter {
                !$0.isOwnWindow
                    && !$0.isAppExcluded
                    && visibleIDs.contains($0.cgWindowID)
                    && !Self.edges(of: $0.frame, near: cursor, slop: slop).isEmpty
            }
        }

        guard !seeds.isEmpty else { return nil }

        // The seeds, plus any window flush with one of their edges: when the cursor sits
        // exactly on a shared border the hit test can pick either side.
        var candidateIDs = Set(seeds.map(\.cgWindowID))
        for seed in seeds {
            let frame = frames[seed.cgWindowID] ?? seed.frame
            for other in allWindows where !candidateIDs.contains(other.cgWindowID)
                && visibleIDs.contains(other.cgWindowID) {
                let otherFrame = frames[other.cgWindowID] ?? other.frame
                let horizontalContact = abs(otherFrame.minX - frame.maxX) <= tolerance || abs(otherFrame.maxX - frame.minX) <= tolerance
                let verticalContact = abs(otherFrame.minY - frame.maxY) <= tolerance || abs(otherFrame.maxY - frame.minY) <= tolerance
                if horizontalContact || verticalContact {
                    candidateIDs.insert(other.cgWindowID)
                }
            }
        }

        self.tracked = candidateIDs.compactMap { id in
            guard let candidate = windowByID[id] else { return nil }
            return Tracked(window: candidate, frame: candidate.frame)
        }

        self.anchoredEdges = tracked.reduce(into: [:]) { result, trackedWindow in
            let edges = Self.edges(of: trackedWindow.frame, near: cursor, slop: slop)
            if !edges.isEmpty {
                result[trackedWindow.window.cgWindowID] = edges
            }
        }

        guard !anchoredEdges.isEmpty else { return nil }

        // When exactly one window has an edge under the cursor the master is known from the
        // start of the drag. On a shared border both sides are anchored (the hit test can pick
        // either), so the first frame change decides and the choice is locked from then on.
        if anchoredEdges.count == 1 {
            self.masterID = anchoredEdges.keys.first
        }

        self.neighbors = allWindows.compactMap { candidate in
            guard !candidate.isOwnWindow,
                  !candidate.isAppExcluded,
                  visibleIDs.contains(candidate.cgWindowID),
                  ScreenUtility.screenContaining(candidate) == screen,
                  let frame = frames[candidate.cgWindowID],
                  frame.intersects(bounds)
            else {
                return nil
            }

            return (
                candidate,
                AdjacentEdgeMath.Neighbor(
                    id: candidate.cgWindowID,
                    frame: frame,
                    minimumSize: candidate.minimumSize ?? .zero,
                    resizable: candidate.isResizable
                )
            )
        }

        log.info("Tracking \(tracked.count) window(s) for adjacent resize coupling, tolerance \(tolerance), gap \(gap), \(visibleIDs.count) of \(allWindows.count) window(s) in the foreground")

        // Apps can settle their frame after the last mouse event; keep the border matched to
        // the window while the drag is alive, not just when a new delta arrives
        // Main actor, like every other entry point: the tracker's state is mutated by the
        // mouse monitors and by `finish()`, so this loop must not run beside them
        self.indicatorRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self else { return }
                resyncIndicator()
            }
        }
    }

    /// Reads the tracked frames and moves adjacent windows when one of them is being resized.
    func tick() {
        guard Defaults[.resizeAdjacentWindows], !Self.isBypassed else { return }

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastTick >= Self.tickInterval else { return }
        lastTick = now

        var didRepaint = false

        for index in tracked.indices {
            // Once a window has proven to be the one being resized, nothing else may take over
            // for the rest of the drag
            if let masterID, tracked[index].window.cgWindowID != masterID { continue }

            let current = tracked[index].window.frame
            let previous = tracked[index].frame
            guard !current.approximatelyEqual(to: previous, tolerance: 1) else { continue }

            tracked[index].frame = current

            // A window we resized ourselves is a follower, not the window under the cursor
            guard !adjustedIDs.contains(tracked[index].window.cgWindowID) else { continue }

            let isResize = AdjacentEdgeMath.isResize(from: previous, to: current)
            guard isResize else { continue }

            // Only edges that sat under the cursor at mouse-down count, so a stale tracker or
            // an app-driven change of another edge can't start a coupling
            let anchors = anchoredEdges[tracked[index].window.cgWindowID] ?? []
            guard !Self.movedEdges(from: previous, to: current).isDisjoint(with: anchors) else { continue }

            apply(from: previous, to: current, resizedID: tracked[index].window.cgWindowID)
            didRepaint = true
        }

        if !didRepaint {
            resyncIndicator()
        }
    }

    /// Keeps every follower glued to the master's edge from its recorded constraint, even when
    /// the flush detection would no longer find it (an app clamping to a minimum size, a jump
    /// larger than the tolerance between two polls, …). The coupling lasts until the drag ends.
    private func enforceFollowers(target: CGRect, masterID: CGWindowID) {
        guard let edgeConstraints = constraints[masterID] else { return }

        for constraint in edgeConstraints {
            guard let index = neighbors.firstIndex(where: { $0.neighbor.id == constraint.neighborID }) else { continue }
            let neighbor = neighbors[index]

            let snapped = AdjacentEdgeMath.snappedFrame(
                for: neighbor.neighbor,
                target: target,
                edge: constraint.edge,
                isPositive: constraint.isPositive,
                gap: gap,
                bounds: bounds
            )

            // This follower is already where it belongs for this target
            guard lastFollowerTargets[constraint.neighborID] != snapped else { continue }
            lastFollowerTargets[constraint.neighborID] = snapped
            adjustedIDs.insert(constraint.neighborID)

            guard !neighbor.window.frame.approximatelyEqual(to: snapped, tolerance: 1) else {
                neighbors[index].neighbor.frame = neighbor.window.frame
                continue
            }

            neighbor.window.setFrameSynchronously(snapped)
            let applied = neighbor.window.frame
            neighbors[index].neighbor.frame = applied
            if let trackedIndex = tracked.firstIndex(where: { $0.window.cgWindowID == constraint.neighborID }) {
                tracked[trackedIndex].frame = applied
            }
        }
    }

    /// Re-reads the master window's frame and moves its border there. Reading on a timer (not
    /// only on drag deltas) is what keeps the border glued to the window when the pointer
    /// stops moving but the app is still applying its size.
    private func resyncIndicator() {
        guard Defaults[.resizeAdjacentWindows], !Self.isBypassed else {
            hideIndicators()
            return
        }

        guard resizeDetected, let masterID else { return }
        guard let window = tracked.first(where: { $0.window.cgWindowID == masterID })?.window
            ?? neighbors.first(where: { $0.neighbor.id == masterID })?.window
        else {
            return
        }

        let frame = window.frame
        showIndicators(for: [masterID: frame])
        enforceFollowers(target: frame, masterID: masterID)
    }

    /// Runs shortly after the drag ends. An abrupt stop can leave the last delta unprocessed
    /// (the polling loop is throttled), so this applies it and then places every neighbor that
    /// was coupled during the drag exactly where the settled frame says it belongs.
    func finish() async {
        guard Defaults[.resizeAdjacentWindows], !constraints.isEmpty else {
            hideIndicators()
            return
        }

        try? await Task.sleep(for: .milliseconds(120))

        // Still holding the trigger key: the user asked for this drag not to be coupled
        guard !Self.isBypassed else {
            hideIndicators()
            return
        }

        // Apply the final delta the throttle may have skipped
        lastTick = 0
        tick()

        for trackedWindow in tracked {
            guard let edgeConstraints = constraints[trackedWindow.window.cgWindowID] else { continue }
            let target = trackedWindow.window.frame

            for constraint in edgeConstraints {
                guard let index = neighbors.firstIndex(where: { $0.neighbor.id == constraint.neighborID }) else { continue }
                let neighbor = neighbors[index]

                let snapped = AdjacentEdgeMath.snappedFrame(
                    for: neighbor.neighbor,
                    target: target,
                    edge: constraint.edge,
                    isPositive: constraint.isPositive,
                    gap: gap,
                    bounds: bounds
                )
                guard !neighbor.window.frame.approximatelyEqual(to: snapped, tolerance: 1) else { continue }

                neighbor.window.setFrameSynchronously(snapped)
                neighbors[index].neighbor.frame = snapped
            }
        }

        hideIndicators()
    }

    private func apply(from original: CGRect, to target: CGRect, resizedID: CGWindowID) {
        // Only the master window — the one whose edge was grabbed — is highlighted, so it is
        // always obvious which window is driving the others.
        masterID = resizedID
        resizeDetected = true
        showIndicators(for: [resizedID: target])

        guard !neighbors.isEmpty else { return }

        let adjustments = AdjacentEdgeMath.adjustments(
            original: original,
            target: target,
            neighbors: neighbors.map(\.neighbor),
            bounds: bounds,
            tolerance: tolerance,
            gap: gap
        )
        guard !adjustments.isEmpty else { return }

        enforceFollowers(target: target, masterID: resizedID)

        for adjustment in adjustments where adjustment.id != resizedID {
            guard let index = neighbors.firstIndex(where: { $0.neighbor.id == adjustment.id }) else { continue }
            let neighborWindow = neighbors[index].window
            let previous = neighbors[index].neighbor.frame

            recordConstraints(old: previous, new: adjustment.frame, neighborID: adjustment.id, target: target, resizedID: resizedID)
            neighbors[index].neighbor.frame = adjustment.frame
            adjustedIDs.insert(adjustment.id)

            // Skip writes that wouldn't change anything, AX writes are expensive
            guard !neighborWindow.frame.approximatelyEqual(to: adjustment.frame, tolerance: 1) else { continue }

            neighborWindow.setFrameSynchronously(adjustment.frame)

            // Mirror what the app actually accepted, so a clamped or animated write is not
            // mistaken for a resize on the next tick
            let applied = neighborWindow.frame
            neighbors[index].neighbor.frame = applied
            if let trackedIndex = tracked.firstIndex(where: { $0.window.cgWindowID == adjustment.id }) {
                tracked[trackedIndex].frame = applied
            }
        }
    }

    /// Edges of `frame` that sit within `slop` of `point`. The cursor may be inside or just
    /// outside the window, and with padding it sits half a gap away from the real frame edge.
    private static func edges(of frame: CGRect, near point: CGPoint, slop: CGFloat) -> Set<AdjacentEdgeMath.CoupledEdge> {
        var edges: Set<AdjacentEdgeMath.CoupledEdge> = []

        let spansVertically = point.y >= frame.minY - slop && point.y <= frame.maxY + slop
        let spansHorizontally = point.x >= frame.minX - slop && point.x <= frame.maxX + slop

        if spansVertically {
            if abs(point.x - frame.minX) <= slop { edges.insert(.leading) }
            if abs(point.x - frame.maxX) <= slop { edges.insert(.trailing) }
        }

        if spansHorizontally {
            if abs(point.y - frame.minY) <= slop { edges.insert(.top) }
            if abs(point.y - frame.maxY) <= slop { edges.insert(.bottom) }
        }

        return edges
    }

    /// Which edges of the window moved between two frames.
    private static func movedEdges(from previous: CGRect, to current: CGRect) -> Set<AdjacentEdgeMath.CoupledEdge> {
        var edges: Set<AdjacentEdgeMath.CoupledEdge> = []
        if abs(current.minX - previous.minX) > 1 { edges.insert(.leading) }
        if abs(current.maxX - previous.maxX) > 1 { edges.insert(.trailing) }
        if abs(current.minY - previous.minY) > 1 { edges.insert(.top) }
        if abs(current.maxY - previous.maxY) > 1 { edges.insert(.bottom) }
        return edges
    }

    /// Mirrors Loop's preview border onto the master window whose edge is being moved.
    private func showIndicators(for frames: [CGWindowID: CGRect]) {
        guard !frames.isEmpty else { return }

        var windows: [CGWindowID: Window] = [:]
        for id in frames.keys {
            windows[id] = tracked.first(where: { $0.window.cgWindowID == id })?.window
                ?? neighbors.first(where: { $0.neighbor.id == id })?.window
        }

        Task { @MainActor in
            AdjacentResizeOverlay.show(frames: frames, windows: windows)
        }
    }

    /// Removes the borders when the drag ends.
    func hideIndicators() {
        indicatorRefreshTask?.cancel()
        indicatorRefreshTask = nil

        Task { @MainActor in
            AdjacentResizeOverlay.hide()
        }
    }

    deinit {
        indicatorRefreshTask?.cancel()
    }

    /// Notes which edge of the resized window each neighbor follows, inferred from the change
    /// the geometry just produced.
    private func recordConstraints(old previous: CGRect, new: CGRect, neighborID: CGWindowID, target: CGRect, resizedID: CGWindowID) {
        let epsilon: CGFloat = 0.5
        let matchTolerance: CGFloat = 1.5
        var set = constraints[resizedID] ?? []

        if abs(new.minX - previous.minX) > epsilon {
            if abs(new.minX - (target.maxX + gap)) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .trailing, isPositive: true))
            } else if abs(new.minX - target.minX) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .leading, isPositive: true))
            }
        }

        if abs(new.maxX - previous.maxX) > epsilon {
            if abs(new.maxX - target.maxX) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .trailing, isPositive: false))
            } else if abs(new.maxX - (target.minX - gap)) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .leading, isPositive: false))
            }
        }

        if abs(new.minY - previous.minY) > epsilon {
            if abs(new.minY - (target.maxY + gap)) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .bottom, isPositive: true))
            } else if abs(new.minY - target.minY) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .top, isPositive: true))
            }
        }

        if abs(new.maxY - previous.maxY) > epsilon {
            if abs(new.maxY - target.maxY) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .bottom, isPositive: false))
            } else if abs(new.maxY - (target.minY - gap)) <= matchTolerance {
                set.insert(EdgeConstraint(neighborID: neighborID, edge: .top, isPositive: false))
            }
        }

        constraints[resizedID] = set
    }
}
