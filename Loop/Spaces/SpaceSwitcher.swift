//
//  SpaceSwitcher.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//
// Ported from InstantSpaceSwitcher by jurplel, MIT License.
// https://github.com/jurplel/InstantSpaceSwitcher/blob/main/LICENSE
//

import AppKit
import Scribe

@MainActor
@Loggable
final class SpaceSwitcher {
    static let shared = SpaceSwitcher()
    private var predictions: [String: PredictionState] = [:]

    struct Prediction: Equatable {
        var observed: UInt64
        var hops: [UInt64]
        var time: TimeInterval

        /// Several hops can arrive as one notification. Landing anywhere off the expected path drops the prediction
        func reconciled(live: UInt64?, now: TimeInterval) -> Prediction? {
            guard let live, !hops.isEmpty, now - time < 1 else { return nil }
            if live == observed { return self }
            guard let index = hops.firstIndex(of: live), index < hops.count - 1 else { return nil }
            return Prediction(observed: live, hops: Array(hops.dropFirst(index + 1)), time: time)
        }
    }

    /// Where a display is expected to end up once its posted swipes land
    struct PredictionState {
        private(set) var prediction: Prediction?
        private(set) var unsettledUntil: TimeInterval = 0

        mutating func reconcile(live: UInt64?, now: TimeInterval) {
            guard let previous = prediction else { return }
            prediction = previous.reconciled(live: live, now: now)
            if prediction == nil, live != previous.hops.last, now - previous.time < 1 {
                // Swipes already posted may still land after an outside switch
                unsettledUntil = max(unsettledUntil, previous.time + 1)
            }
        }

        func isSettled(now: TimeInterval) -> Bool {
            prediction == nil && now >= unsettledUntil
        }

        func currentIndex(in spaces: [SkyLightToolBelt.ManagedSpace], live: UInt64) -> Int? {
            spaces.firstIndex { $0.id == (prediction?.hops.last ?? live) }
        }

        enum NextStep: Equatable {
            case complete
            case wait
            case swipe(to: Int)
        }

        /// Picks the next swipe toward `target`. Reversals wait for queued swipes to land first
        func nextStep(in spaces: [SkyLightToolBelt.ManagedSpace], live: UInt64, target: Int, now: TimeInterval) -> NextStep? {
            guard let current = currentIndex(in: spaces, live: live),
                  let actual = spaces.firstIndex(where: { $0.id == live }),
                  spaces.indices.contains(target) else { return nil }
            if current == target { return .complete }
            guard now >= unsettledUntil else { return .wait }
            let queued = (prediction?.hops ?? []).compactMap { id in spaces.firstIndex { $0.id == id } }
            guard queued.count == (prediction?.hops.count ?? 0) else { return .wait }
            let direction = target > current ? 1 : -1
            // Queued swipes plus this one must fit before the edge, in order
            let capacity = direction > 0 ? spaces.count - 1 - actual : actual
            guard queued.count < capacity,
                  queued.enumerated().allSatisfy({ offset, index in index == actual + (offset + 1) * direction }) else { return .wait }
            let steps = SpaceSwitcher.boundedSteps(from: current, to: target, possibleIndices: [actual] + queued, count: spaces.count)
            let isReversal = (target - current) * (current - actual) < 0
            guard steps != 0, !isReversal else { return .wait }
            return .swipe(to: current + (steps > 0 ? 1 : -1))
        }

        mutating func recordHop(to spaceID: UInt64, live: UInt64, now: TimeInterval) {
            var next = prediction ?? Prediction(observed: live, hops: [], time: now)
            next.hops.append(spaceID)
            next.time = now
            prediction = next
        }
    }

    private var observer: NSObjectProtocol?
    private var lastRequest: Task<Bool, Never>?

    private init() {
        self.observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reconcile(displays: SkyLightToolBelt.copyDisplaysWithSpaces())
            }
        }
    }

    private func reconcile(displays: [SkyLightToolBelt.ManagedDisplay]) {
        let now = ProcessInfo.processInfo.systemUptime
        for (identifier, var state) in predictions {
            let live = displays.first { $0.identifier == identifier }?.currentSpace.id
            state.reconcile(live: live, now: now)
            predictions[identifier] = state.isSettled(now: now) ? nil : state
        }
    }

    /// Waits until every posted swipe has landed or its prediction has expired
    func waitUntilSettled() async -> Bool {
        while !Task.isCancelled {
            reconcile(displays: SkyLightToolBelt.copyDisplaysWithSpaces())
            if predictions.isEmpty { return true }
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
        }
        return false
    }

    static func cursorDisplay(allowFallback: Bool = true) -> SkyLightToolBelt.ManagedDisplay? {
        if let display = NSScreen.screenWithMouse?.managedDisplay {
            return display
        }
        guard allowFallback else { return nil }
        let displays = SkyLightToolBelt.copyDisplaysWithSpaces()
        return displays.first { $0.currentSpace.id == SkyLightToolBelt.activeSpaceID() } ?? displays.first
    }

    nonisolated static func targetIndex(in spaces: [SkyLightToolBelt.ManagedSpace], current: Int, destination: SpaceDestination) -> Int? {
        guard spaces.indices.contains(current) else { return nil }
        switch destination {
        case .nextSpace:
            return spaces.indices.first { $0 > current && spaces[$0].isDesktop } ?? current
        case .previousSpace:
            return spaces.indices.reversed().first { $0 < current && spaces[$0].isDesktop } ?? current
        case let .desktop(number):
            let desktops = spaces.indices.filter { spaces[$0].isDesktop }
            guard number > 0, !desktops.isEmpty else { return nil }
            return desktops[Int(min(number, UInt(desktops.count))) - 1]
        }
    }

    func switchDesktop(_ destination: SpaceDestination) async -> Bool {
        // Each request starts once the previous one has posted its swipes, so it plans from where they'll land
        let previous = lastRequest
        let request = Task {
            _ = await previous?.value
            return await switchDesktop(target: destination)
        }
        lastRequest = request
        return await withTaskCancellationHandler {
            await request.value
        } onCancel: {
            request.cancel()
        }
    }

    private func switchDesktop(target: SpaceDestination) async -> Bool {
        guard !Task.isCancelled, !DockWindowMover.shared.isDragging, !MissionControl.isShowing,
              let display = Self.cursorDisplay() else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + 1.1
        var state = predictions[display.identifier] ?? PredictionState()
        var snapshot = display
        // Let stale swipes land first, since they change where a relative switch starts from
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            state = predictions[display.identifier] ?? PredictionState()
            state.reconcile(live: snapshot.currentSpace.id, now: now)
            predictions[display.identifier] = state.isSettled(now: now) ? nil : state
            if now >= state.unsettledUntil { break }
            guard now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
            guard !Task.isCancelled, !DockWindowMover.shared.isDragging, !MissionControl.isShowing,
                  let fresh = Self.cursorDisplay(), fresh.identifier == display.identifier else { return false }
            snapshot = fresh
        }
        guard let current = state.currentIndex(in: snapshot.spaces, live: snapshot.currentSpace.id),
              let destination = Self.targetIndex(in: snapshot.spaces, current: current, destination: target) else { return false }

        // Already there, or clamped at the edge
        guard destination != current else { return true }
        let velocity = 2000 * Double(abs(destination - current))
        let gestureDeadline = ProcessInfo.processInfo.systemUptime + 1.1

        while !Task.isCancelled, !DockWindowMover.shared.isDragging, !MissionControl.isShowing {
            guard let fresh = Self.cursorDisplay(), fresh.identifier == display.identifier,
                  fresh.spaces == snapshot.spaces else { return false }
            let freshID = fresh.currentSpace.id
            let time = ProcessInfo.processInfo.systemUptime
            state = predictions[fresh.identifier] ?? PredictionState()
            state.reconcile(live: freshID, now: time)
            predictions[fresh.identifier] = state.isSettled(now: time) ? nil : state
            guard let predictedIndex = state.currentIndex(in: fresh.spaces, live: freshID),
                  let step = state.nextStep(in: fresh.spaces, live: freshID, target: destination, now: time) else { return false }
            switch step {
            case .complete:
                return true
            case .wait:
                guard time < gestureDeadline else { return false }
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
            case let .swipe(index):
                // An outside switch went past the target, so stop rather than turn back
                guard (index - predictedIndex) * (destination - current) > 0 else { return true }
                guard postSwipe(right: index > predictedIndex, velocity: velocity) else {
                    log.error("Could not post desktop switch gesture")
                    return false
                }
                state.recordHop(to: fresh.spaces[index].id, live: freshID, now: time)
                predictions[fresh.identifier] = state
                if index == destination { return true }
            }
        }
        return false
    }

    /// Limits a burst so it can't run past the edge from wherever a queued swipe might land
    nonisolated static func boundedSteps(from current: Int, to target: Int, possibleIndices: [Int], count: Int) -> Int {
        guard (0 ..< count).contains(current), (0 ..< count).contains(target) else { return 0 }
        let steps = target - current
        if steps > 0 {
            return min(steps, count - 1 - (possibleIndices.max() ?? current))
        }
        return max(steps, -(possibleIndices.min() ?? current))
    }

    private func postSwipe(right: Bool, velocity: Double) -> Bool {
        var events: [CGEvent] = []
        for phase: Int64 in [1, 2, 4] {
            guard let event = CGEvent(source: nil) else { return false }
            func integer(_ field: UInt32, _ value: Int64) {
                event.setIntegerValueField(CGEventField(rawValue: field)!, value: value)
            }
            func double(_ field: UInt32, _ value: Double) {
                event.setDoubleValueField(CGEventField(rawValue: field)!, value: value)
            }
            integer(55, 30)
            integer(110, 23)
            integer(132, phase)
            integer(123, 1)
            event.markAsPostedByLoop()
            if #available(macOS 27.0, *) {
                var valid = DarwinBoolean(false)
                // The setting can change while Loop runs
                CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
                let natural = CFPreferencesGetAppBooleanValue("com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication, &valid)
                let sign = (right ? -1.0 : 1.0) * (!valid.boolValue || natural ? 1 : -1)
                double(124, sign * 0.000016)
                integer(134, phase)
                double(138, 3)
                double(169, Double(mach_absolute_time()))
                double(125, 0.1)
                let fling = phase == 4 ? sign * 9999 : 0
                double(129, fling)
                guard let augmented = DockSwipePayload.augment(event, phase: phase, sign: sign, velocity: fling),
                      let companion = CGEvent(source: nil) else { return false }
                augmented.markAsPostedByLoop()
                companion.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)
                companion.markAsPostedByLoop()
                events += [augmented, companion]
            } else {
                let sign = right ? 1.0 : -1.0
                double(124, sign * 0.000016)
                double(129, sign * velocity)
                double(130, sign * velocity)
                events.append(event)
            }
        }
        for event in events { event.post(tap: .cgSessionEventTap) }
        return true
    }
}
