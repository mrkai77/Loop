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
        let edge: Edge
        let isPositive: Bool
    }

    private var tracked: [Tracked] = []
    private var neighbors: [(window: Window, neighbor: AdjacentEdgeMath.Neighbor)] = []
    private var constraints: [CGWindowID: Set<EdgeConstraint>] = [:]
    /// Windows this drag has already moved. They must never be mistaken for the window the
    /// user is dragging when an app clamps or animates our write.
    private var adjustedIDs: Set<CGWindowID> = []
    /// Followers whose records this drag has already cleared, so repeated moves only pay once.
    private var erasedRecordIDs: Set<CGWindowID> = []
    /// Which edges of each tracked window sat under the cursor at mouse-down. Only those
    /// edges count as being dragged, which keeps clicks in the middle of a window from ever
    /// being treated as an edge resize.
    private var anchoredEdges: [CGWindowID: Set<Edge>] = [:]
    private let screen: NSScreen
    private let bounds: CGRect
    private let tolerance: CGFloat
    private let gap: CGFloat
    /// The stacking order and frames captured at mouse-down, so shared-border visibility
    /// stays fixed for the whole drag even as the windows move.
    private let occlusion: WindowOcclusion.Snapshot
    private let initialFrames: [CGWindowID: CGRect]
    private var lastTick: CFAbsoluteTime = 0
    /// Last frame written for each follower, so a clamped window is not rewritten every tick.
    private var lastFollowerTargets: [CGWindowID: CGRect] = [:]
    /// Whether an actual resize has been seen, so a click near an edge doesn't start coupling
    private var resizeDetected = false
    /// The window whose edge the user grabbed; its followers are kept in sync with the app.
    private var masterID: CGWindowID?
    private var resyncTask: Task<(), Never>?
    /// One-shot diagnostics, so a drag logs each unusual state once instead of every tick.
    private var didLogIgnoredResize = false
    private var didLogEmptyAdjustments = false

    /// Minimum time between two updates, so a fast drag can't flood the AX API.
    private static let tickInterval: CFAbsoluteTime = 1.0 / 30.0

    /// Holding the trigger key suspends coupling, so a single window can be resized
    /// freely without disturbing its neighbors.
    private static var isBypassed: Bool {
        AdjacentWindowCoupling.isTriggerKeyHeld
    }

    /// Extra distance (in points) from a window edge that still counts as grabbing it.
    /// Half the padding gap is added on top, because with padding the cursor sits in the gap
    /// between two frames rather than on either edge.
    static let edgeSlop: CGFloat = 10

    /// - Parameters:
    ///   - window: The window under the cursor at mouse-down, when one could be resolved.
    ///   - cursor: The cursor position at mouse-down, in Loop's flipped screen space.
    ///   - stashedIDs: The windows `StashManager` currently has stashed.
    ///   - initialFrame: `window`'s frame at mouse-down, when the tracker starts late (the
    ///     fallback path runs mid-drag). Without it the first resize is measured from a frame
    ///     the drag already moved, so the border it started from matches nothing.
    init?(window: Window?, cursor: CGPoint, stashedIDs: Set<CGWindowID>, initialFrame: CGRect? = nil) {
        guard Defaults[.resizeAdjacentWindows] else { return nil }

        guard let screen = window.flatMap(ScreenUtility.screenContaining)
            ?? NSScreen.screenWithMouse
            ?? NSScreen.main
        else {
            Log.debug("Adjacent resize: no screen for \(String(describing: window)) at \(cursor)")
            return nil
        }

        self.screen = screen
        self.bounds = screen.cgSafeScreenFrame
        self.tolerance = AdjacentWindowCoupling.effectiveTolerance()
        self.gap = AdjacentWindowCoupling.effectiveGap(for: screen)

        let slop = Self.edgeSlop + gap / 2

        // A click in the middle of a window is a move, not an edge drag: bail out before
        // enumerating every window, so regular clicks stay cheap
        if let window,
           !window.isOwnWindow,
           !window.isAppExcluded,
           Self.edges(of: window.frame, near: cursor, slop: slop).isEmpty {
            Log.debug("Adjacent resize: click at \(cursor) is \(window.frame) away from every edge of \(window.cgWindowID)")
            return nil
        }

        // Skip the full scan only when no edge drag is possible. A regular clicked window
        // always has an edge near the cursor at this point (the mid-window check above
        // returned otherwise), so its grabs must always reach the scan, exactly as before.
        // Only window-less clicks and clicks on Loop's own or excluded apps' windows can
        // skip — and only when no eligible window-server edge is near either (desktop,
        // menu bar, gaps). Window-server bounds only, no AX reads.
        if window == nil || window?.isOwnWindow == true || window?.isAppExcluded == true {
            let edgeNearCursor = WindowUtility.serverWindows().contains { serverWindow in
                !serverWindow.isOwn && !serverWindow.isExcluded && !stashedIDs.contains(serverWindow.id)
                    && !Self.edges(of: serverWindow.frame, near: cursor, slop: slop).isEmpty
            }
            guard edgeNearCursor else {
                Log.debug("Adjacent resize: no window edge near \(cursor), skipping the scan")
                return nil
            }
        }

        let scan = AdjacentWindowCoupling.scanWindows(stashedIDs: stashedIDs)
        let allWindows = scan.allWindows
        let windowByID = scan.windowByID
        let frames = scan.frames
        let visibleIDs = scan.visibleIDs
        self.occlusion = scan.occlusion
        self.initialFrames = frames

        // Seed with the clicked window, or with whatever edge happens to sit under the
        // cursor when the click landed just outside every window.
        // The clicked window always counts — clicking it is intent — but every window found
        // by scanning has to be in the foreground to be picked.
        var seeds: [Window] = []
        if let window, windowByID[window.cgWindowID] != nil {
            seeds = [window]
        } else {
            seeds = allWindows.filter {
                visibleIDs.contains($0.cgWindowID)
                    && !Self.edges(of: $0.frame, near: cursor, slop: slop).isEmpty
            }
        }

        guard !seeds.isEmpty else {
            Log.debug("Adjacent resize: no window with an edge at \(cursor), \(allWindows.count) scanned, \(visibleIDs.count) in the foreground")
            return nil
        }

        // The seeds, plus any window flush with one of their edges: when the cursor sits
        // exactly on a shared border the hit test can pick either side.
        var candidateIDs = Set(seeds.map(\.cgWindowID))
        for seed in seeds {
            let frame = frames[seed.cgWindowID] ?? seed.frame
            for other in allWindows where !candidateIDs.contains(other.cgWindowID)
                && visibleIDs.contains(other.cgWindowID) {
                let otherFrame = frames[other.cgWindowID] ?? other.frame
                // Match flush and padding-distance contact, like the geometry does, so a
                // padded neighbor on the far side of the gap is still tracked
                let horizontalContact = abs(otherFrame.minX - frame.maxX) <= tolerance
                    || abs(otherFrame.minX - (frame.maxX + gap)) <= tolerance
                    || abs(otherFrame.maxX - frame.minX) <= tolerance
                    || abs(otherFrame.maxX - (frame.minX - gap)) <= tolerance
                let verticalContact = abs(otherFrame.minY - frame.maxY) <= tolerance
                    || abs(otherFrame.minY - (frame.maxY + gap)) <= tolerance
                    || abs(otherFrame.maxY - frame.minY) <= tolerance
                    || abs(otherFrame.maxY - (frame.minY - gap)) <= tolerance
                if horizontalContact || verticalContact {
                    candidateIDs.insert(other.cgWindowID)
                }
            }
        }

        self.tracked = candidateIDs.compactMap { id in
            guard let candidate = windowByID[id] else { return nil }
            let frame = id == window?.cgWindowID ? (initialFrame ?? candidate.frame) : candidate.frame
            return Tracked(window: candidate, frame: frame)
        }

        self.anchoredEdges = tracked.reduce(into: [:]) { result, trackedWindow in
            let edges = Self.edges(of: trackedWindow.frame, near: cursor, slop: slop)
            if !edges.isEmpty {
                result[trackedWindow.window.cgWindowID] = edges
            }
        }

        guard !anchoredEdges.isEmpty else {
            Log.debug("Adjacent resize: no grabbed edge at \(cursor) on tracked \(tracked.map(\.window.cgWindowID)), slop \(slop)")
            return nil
        }

        // A single anchored edge names the master from the start. On a shared border both
        // sides are anchored and the window server may hand the resize to either of them,
        // whatever the click landed on, so the first frame change decides and then locks the
        // choice: picking the clicked window here would ignore the window that really resizes.
        if anchoredEdges.count == 1 {
            self.masterID = anchoredEdges.keys.first
        }

        self.neighbors = allWindows.compactMap { candidate in
            guard visibleIDs.contains(candidate.cgWindowID),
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
                    resizable: candidate.isResizable,
                    anchorFrame: frame
                )
            )
        }

        let nonResizableIDs = neighbors.compactMap { $0.neighbor.resizable ? nil : $0.neighbor.id }
        log.debug("Tracking \(tracked.map(\.window.cgWindowID)) for adjacent resize coupling, grabbed edges \(anchoredEdges.mapValues { $0.map { String(describing: $0) } })")
        log.debug("Coupling neighbors \(neighbors.map { "\($0.neighbor.id)\($0.neighbor.frame)" }), non-resizable \(nonResizableIDs), \(visibleIDs.count) of \(allWindows.count) window(s) in the foreground, tolerance \(tolerance), gap \(gap)")

        // Apps can settle their frame after the last mouse event; keep followers matched to
        // the master while the drag is alive, not just when a new delta arrives.
        // Main actor, like every other entry point: the tracker's state is mutated by the
        // mouse monitors and by `finish()`, so this loop must not run beside them
        self.resyncTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled, let self else { return }
                resyncFollowers()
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
            let moved = Self.movedEdges(from: previous, to: current)
            guard !moved.isDisjoint(with: anchors) else {
                if !didLogIgnoredResize {
                    didLogIgnoredResize = true
                    log.debug("Ignored resize of \(tracked[index].window.cgWindowID): moved \(moved.map { String(describing: $0) }), grabbed \(anchors.map { String(describing: $0) })")
                }
                continue
            }

            apply(from: previous, to: current, resizedID: tracked[index].window.cgWindowID)
            didRepaint = true
        }

        if !didRepaint {
            resyncFollowers()
        }
    }

    /// Keeps every follower glued to the master's edge from its recorded constraint, even when
    /// the flush detection would no longer find it (an app clamping to a minimum size, a jump
    /// larger than the tolerance between two polls, …). The coupling lasts until the drag ends.
    private func enforceFollowers(target: CGRect, masterID: CGWindowID) {
        guard let edgeConstraints = constraints[masterID] else { return }

        for constraint in edgeConstraints {
            guard let index = neighbors.firstIndex(where: { $0.neighbor.id == constraint.neighborID }) else { continue }
            var neighbor = neighbors[index]
            // Keep the far edge fixed against where the window actually is
            neighbor.neighbor.frame = neighbor.window.frame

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

            eraseRecords(for: neighbor.window)
            neighbor.window.setFrameSynchronously(snapped)
            let applied = reanchorFollower(
                neighbor.window,
                edge: constraint.edge,
                isPositive: constraint.isPositive
            )
            neighbors[index].neighbor.frame = applied
            if let trackedIndex = tracked.firstIndex(where: { $0.window.cgWindowID == constraint.neighborID }) {
                tracked[trackedIndex].frame = applied
            }
        }
    }

    /// Re-reads the master window's frame and keeps every follower glued to it. Reading on a
    /// timer (not only on drag deltas) is what keeps followers matched when the pointer stops
    /// moving but the app is still applying its size.
    private func resyncFollowers() {
        guard Defaults[.resizeAdjacentWindows], !Self.isBypassed else {
            stopResync()
            return
        }

        guard resizeDetected, let masterID else { return }
        guard let window = tracked.first(where: { $0.window.cgWindowID == masterID })?.window
            ?? neighbors.first(where: { $0.neighbor.id == masterID })?.window
        else {
            return
        }

        enforceFollowers(target: window.frame, masterID: masterID)
    }

    /// Runs shortly after the drag ends. An abrupt stop can leave the last delta unprocessed
    /// (the polling loop is throttled), so this applies it and then places every neighbor that
    /// was coupled during the drag exactly where the settled frame says it belongs.
    func finish() async {
        guard Defaults[.resizeAdjacentWindows] else {
            stopResync()
            return
        }

        // Capture the bypass state at mouse-up: checking it after the settle delay would snap
        // neighbors the user released the trigger key to leave alone
        let wasBypassed = Self.isBypassed

        try? await Task.sleep(for: .milliseconds(120))

        // The user asked for this drag not to be coupled
        guard !wasBypassed else {
            stopResync()
            return
        }

        // Apply the final delta the throttle may have skipped — always, even when no
        // constraint was recorded yet, since this tick may be the one that records it
        lastTick = 0
        tick()

        for trackedWindow in tracked {
            guard let edgeConstraints = constraints[trackedWindow.window.cgWindowID] else { continue }
            let target = trackedWindow.window.frame

            for constraint in edgeConstraints {
                guard let index = neighbors.firstIndex(where: { $0.neighbor.id == constraint.neighborID }) else { continue }
                var neighbor = neighbors[index]
                neighbor.neighbor.frame = neighbor.window.frame

                let snapped = AdjacentEdgeMath.snappedFrame(
                    for: neighbor.neighbor,
                    target: target,
                    edge: constraint.edge,
                    isPositive: constraint.isPositive,
                    gap: gap,
                    bounds: bounds
                )
                guard !neighbor.window.frame.approximatelyEqual(to: snapped, tolerance: 1) else { continue }

                eraseRecords(for: neighbor.window)
                neighbor.window.setFrameSynchronously(snapped)
                neighbors[index].neighbor.frame = reanchorFollower(
                    neighbor.window,
                    edge: constraint.edge,
                    isPositive: constraint.isPositive
                )
            }
        }

        stopResync()
    }

    private func apply(from original: CGRect, to target: CGRect, resizedID: CGWindowID) {
        masterID = resizedID
        resizeDetected = true

        guard !neighbors.isEmpty else { return }

        // Match against where the neighbors are now, not against the frames booked earlier:
        // a stored frame drifts as soon as a tick updates it, and then the window stops being
        // recognized on the border it is still sitting on
        for index in neighbors.indices where neighbors[index].neighbor.id != resizedID {
            neighbors[index].neighbor.frame = neighbors[index].window.frame
        }

        let adjustments = AdjacentEdgeMath.adjustments(
            original: original,
            target: target,
            // The resized window is never its own neighbor, like in the coupling path
            neighbors: neighbors.map(\.neighbor).filter { $0.id != resizedID },
            bounds: bounds,
            tolerance: tolerance,
            gap: gap,
            // Dragging an edge moves the aligned edges of the windows beside it as well
            includeAlignedEdges: true
        )
        // Keep the windows coupled earlier in the drag glued to the master even when this
        // delta jumped past the flush tolerance: a fast drag leaves no neighbour edge on the
        // line, and only the recorded constraints can still place the followers
        enforceFollowers(target: target, masterID: resizedID)

        guard !adjustments.isEmpty else {
            if !didLogEmptyAdjustments {
                didLogEmptyAdjustments = true
                let live = neighbors.map { "\($0.neighbor.id)\($0.neighbor.frame)" }
                log.debug("Resize of \(resizedID) \(original) -> \(target) coupled no new neighbors; live \(live)")
            }
            return
        }

        let masterStart = initialFrames[resizedID] ?? original

        for adjustment in adjustments where adjustment.id != resizedID {
            guard let index = neighbors.firstIndex(where: { $0.neighbor.id == adjustment.id }) else { continue }
            // The shared border has to be visible at mouse-down, not just most of the window
            guard let constraintEdge = adjustment.edge,
                  let isPositive = adjustment.isPositive,
                  let edge = adjustment.neighborEdge,
                  let startFrame = initialFrames[adjustment.id],
                  !occlusion.isBorderCovered(
                      id: adjustment.id,
                      frame: startFrame,
                      edge: edge,
                      sharedWith: masterStart
                  )
            else { continue }
            let neighborWindow = neighbors[index].window

            // The geometry reports which edge matched (before clamping), so a neighbor the
            // app clamped to its minimum size is still tracked and snapped back later
            if let edge = adjustment.edge, let isPositive = adjustment.isPositive {
                constraints[resizedID, default: []].insert(
                    EdgeConstraint(neighborID: adjustment.id, edge: edge, isPositive: isPositive)
                )
            }
            neighbors[index].neighbor.frame = adjustment.frame
            adjustedIDs.insert(adjustment.id)

            // Skip writes that wouldn't change anything, AX writes are expensive
            guard !neighborWindow.frame.approximatelyEqual(to: adjustment.frame, tolerance: 1) else { continue }

            eraseRecords(for: neighborWindow)
            neighborWindow.setFrameSynchronously(adjustment.frame)

            // Mirror what the app actually accepted, then put the far edge back where it was
            // at mouse-down if the app rejected the requested size
            let applied = reanchorFollower(
                neighborWindow,
                edge: constraintEdge,
                isPositive: isPositive
            )
            neighbors[index].neighbor.frame = applied
            if let trackedIndex = tracked.firstIndex(where: { $0.window.cgWindowID == adjustment.id }) {
                tracked[trackedIndex].frame = applied
            }
            log.debug("Adjacent resize: moved \(adjustment.id) to \(applied), asked \(adjustment.frame)")
        }
    }

    /// Clears a moved follower's records once per drag, like the dragged window.
    private func eraseRecords(for window: Window) {
        guard erasedRecordIDs.insert(window.cgWindowID).inserted else { return }
        Task { await WindowRecords.shared.eraseRecords(for: window) }
    }

    /// Puts a follower's far edge back where it was at mouse-down after the app accepts a
    /// different size, so a rejected write cannot drag the anchor offscreen.
    private func reanchorFollower(_ window: Window, edge: Edge, isPositive: Bool) -> CGRect {
        let applied = window.frame
        guard let anchorFrame = initialFrames[window.cgWindowID] else { return applied }

        let anchored = AdjacentEdgeMath.preservingFarEdge(
            applied,
            anchorFrame: anchorFrame,
            edge: edge,
            isPositive: isPositive
        )
        guard !applied.approximatelyEqual(to: anchored, tolerance: 1) else { return applied }

        window.setFrameSynchronously(anchored)
        return window.frame
    }

    /// Edges of `frame` that sit within `slop` of `point`. The cursor may be inside or just
    /// outside the window, and with padding it sits half a gap away from the real frame edge.
    private static func edges(of frame: CGRect, near point: CGPoint, slop: CGFloat) -> Set<Edge> {
        var edges: Set<Edge> = []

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
    private static func movedEdges(from previous: CGRect, to current: CGRect) -> Set<Edge> {
        var edges: Set<Edge> = []
        if abs(current.minX - previous.minX) > 1 { edges.insert(.leading) }
        if abs(current.maxX - previous.maxX) > 1 { edges.insert(.trailing) }
        if abs(current.minY - previous.minY) > 1 { edges.insert(.top) }
        if abs(current.maxY - previous.maxY) > 1 { edges.insert(.bottom) }
        return edges
    }

    /// Stops the resync loop when the drag ends.
    func stopResync() {
        resyncTask?.cancel()
        resyncTask = nil
    }

    deinit {
        resyncTask?.cancel()
    }
}
