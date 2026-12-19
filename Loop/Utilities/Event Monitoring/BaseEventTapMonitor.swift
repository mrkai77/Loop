//
//  BaseEventTapMonitor.swift
//  Loop
//
//  Created by Kai Azim on 2023-09-07.
//

import CoreGraphics
import Foundation
import Scribe

/// Base class to share common functionality. DO NOT USE DIRECTLY!
@Loggable
class BaseEventTapMonitor: EventMonitorProtocol, Identifiable, Equatable {
    // Allow at most 5 restarts within any 2 second window before giving up
    private static let restartWindow: Duration = .seconds(2)
    private static let cascadePause: TimeInterval = 2
    private static let maxRestartsInWindow = 5

    /// Delay between attempts to re-enable a tap that the system still reports as disabled.
    private static let reenableRetryDelay: TimeInterval = 1

    let id = UUID()

    private var eventTap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var runLoopSource: CFRunLoopSource?
    private var readableIdentifier: String?
    private(set) var isEnabled: Bool = false

    /// True while the tap's refcon holds a passRetained reference to self
    private var refconRetainOutstanding: Bool = false

    private var restartTimestamps: [ContinuousClock.Instant] = []

    /// True while a delayed re-enable check is queued on `EventTapThread`.
    private var isReenableCheckScheduled = false

    deinit {
        tearDownEventTap()
    }

    /// Subclasses must pass `Unmanaged.passRetained(self).toOpaque()` as the tap's userInfo
    /// before calling this, so the base class can balance that retain in `tearDownEventTap`
    func setupRunLoopSource(eventTap: CFMachPort, readableIdentifier: String) {
        let runLoop = EventTapThread.shared.runLoop
        self.readableIdentifier = readableIdentifier

        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0) else {
            CFMachPortInvalidate(eventTap)
            Unmanaged.passUnretained(self).release()
            return
        }

        refconRetainOutstanding = true
        self.eventTap = eventTap
        self.runLoop = runLoop
        self.runLoopSource = runLoopSource
        CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)
        CFRunLoopWakeUp(runLoop)
    }

    func start() {
        guard let eventTap else { return }

        guard CFMachPortIsValid(eventTap) else {
            let identifier = readableIdentifier ?? id.uuidString
            log.warn("Event tap '\(identifier)' mach port is invalid, tearing down")
            tearDownEventTap()
            return
        }

        isEnabled = true

        if let readableIdentifier {
            log.info("Starting BaseEventTapMonitor '\(readableIdentifier)'")
        } else {
            log.info("Starting BaseEventTapMonitor with ID \(id)")
        }

        CGEvent.tapEnable(tap: eventTap, enable: true)
    }

    func stop() {
        guard eventTap != nil else { return }

        if let readableIdentifier {
            log.info("Stopping BaseEventTapMonitor '\(readableIdentifier)'")
        } else {
            log.info("Stopping BaseEventTapMonitor with ID \(id)")
        }

        tearDownEventTap()
    }

    static func == (lhs: BaseEventTapMonitor, rhs: BaseEventTapMonitor) -> Bool {
        lhs.id == rhs.id
    }

    /// Re-enables the tap after the system disabled it.
    /// If it's restarting too frequently, pauses first so a stalled tap doesn't keep interrupting input.
    ///
    /// Re-enabling can silently fail while the system still wants taps off, for example while secure
    /// event input is active (password fields, the lock screen, display sleep). Because a disabled tap
    /// receives no further events, a failed re-enable would otherwise leave it disabled until Loop restarts.
    func attemptRestart() {
        let now = ContinuousClock.now
        let windowStart = now - Self.restartWindow
        restartTimestamps.removeAll { $0 < windowStart }
        restartTimestamps.append(now)

        guard restartTimestamps.count > Self.maxRestartsInWindow else {
            start()
            scheduleReenableCheckIfNeeded()
            return
        }

        let identifier = readableIdentifier ?? id.uuidString
        log.warn("Event tap '\(identifier)' restart cascade detected, pausing for \(Self.cascadePause)s")
        restartTimestamps.removeAll()

        scheduleReenableCheck(after: Self.cascadePause)
    }

    /// Schedules another re-enable attempt if the system did not accept the latest one.
    private func scheduleReenableCheckIfNeeded() {
        guard let eventTap, isEnabled, !CGEvent.tapIsEnabled(tap: eventTap) else { return }

        let identifier = readableIdentifier ?? id.uuidString
        log.warn("Event tap '\(identifier)' is still disabled, retrying every \(Self.reenableRetryDelay)s until it is re-enabled")

        scheduleReenableCheck(after: Self.reenableRetryDelay)
    }

    /// Runs ``retryReenableTap()`` on `EventTapThread` after `delay`.
    /// - Parameter delay: how long to wait before checking the tap's state again.
    private func scheduleReenableCheck(after delay: TimeInterval) {
        guard !isReenableCheckScheduled else { return }
        isReenableCheckScheduled = true

        let runLoop = EventTapThread.shared.runLoop
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes as CFTypeRef) { [weak self] in
                guard let self else { return }
                isReenableCheckScheduled = false
                retryReenableTap()
            }
            CFRunLoopWakeUp(runLoop)
        }
    }

    /// Re-enables the tap if the system still reports it as disabled, and keeps checking until it takes effect.
    private func retryReenableTap() {
        guard isEnabled, let eventTap else { return }

        guard CFMachPortIsValid(eventTap) else {
            let identifier = readableIdentifier ?? id.uuidString
            log.warn("Event tap '\(identifier)' mach port is invalid, tearing down")
            tearDownEventTap()
            return
        }

        guard !CGEvent.tapIsEnabled(tap: eventTap) else { return }

        CGEvent.tapEnable(tap: eventTap, enable: true)

        guard !CGEvent.tapIsEnabled(tap: eventTap) else {
            let identifier = readableIdentifier ?? id.uuidString
            log.info("Event tap '\(identifier)' was re-enabled after retrying")
            return
        }

        scheduleReenableCheck(after: Self.reenableRetryDelay)
    }

    private func tearDownEventTap() {
        guard eventTap != nil || runLoopSource != nil else { return }

        let eventTap = eventTap
        let runLoop = runLoop
        let runLoopSource = runLoopSource

        self.eventTap = nil
        self.runLoop = nil
        self.runLoopSource = nil
        isEnabled = false

        // Balance the passRetained from setup on the tap thread, after invalidation,
        // so any in-flight callback finishes before self can deallocate
        let releaseToken: Unmanaged<BaseEventTapMonitor>? = refconRetainOutstanding ? Unmanaged.passUnretained(self) : nil
        refconRetainOutstanding = false

        if let eventTap, CFMachPortIsValid(eventTap) {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }

        guard let runLoop, let runLoopSource else {
            if let eventTap, CFMachPortIsValid(eventTap) {
                CFMachPortInvalidate(eventTap)
            }
            releaseToken?.release()
            return
        }

        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes as CFTypeRef) {
            if let eventTap, CFMachPortIsValid(eventTap) {
                CFMachPortInvalidate(eventTap)
            }
            CFRunLoopRemoveSource(runLoop, runLoopSource, .commonModes)
            releaseToken?.release()
        }
        CFRunLoopWakeUp(runLoop)
    }
}
