//
//  PermissionGuideManager.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import Scribe
import SwiftUI

/// Walks the user through granting System & App Protection Override, which macOS 27.3 split into several
/// steps in System Settings.
///
/// It needs no permission itself: it works out the current step from System Settings' window frames and
/// shows a hint card beside the right part of the window. The guide ends at the Touch ID / password prompt,
/// or as soon as access is granted, and leaves System Settings open either way.
@available(macOS 26.0, *)
@Loggable
@MainActor
final class PermissionGuideManager {
    static let shared = PermissionGuideManager()

    private(set) var isRunning = false

    private let hintController = PermissionHintController()
    private let menuTrackingObserver = MenuTrackingObserver()
    private var stepDetector = PermissionGuideStepDetector()
    private var reviewTracker = PermissionReviewTracker()
    private var inputPoller = GlobalInputPoller()
    private var pollingTask: Task<(), Never>?

    private init() {}

    func start() {
        guard !AXIsProcessTrusted(), !isRunning else { return }

        log.info("Starting the permission guide")
        stepDetector.reset()
        reviewTracker.reset()
        inputPoller = GlobalInputPoller()
        isRunning = true

        NSWorkspace.shared.open(SystemSettingsWindowReader.protectionOverridePaneURL)

        pollingTask = Task { [weak self] in
            while !Task.isCancelled, let self, self.isRunning {
                self.update()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func stop() {
        guard isRunning else { return }

        log.info("Stopping the permission guide")
        isRunning = false
        pollingTask?.cancel()
        pollingTask = nil
        hintController.close()
    }

    private func update() {
        if AXIsProcessTrusted() {
            log.info("Access was granted")
            stop()
            return
        }

        let now = Date.now
        let snapshot = SystemSettingsWindowReader.snapshot()
        let events = inputPoller.poll(now: now)

        guard
            let snapshot,
            var detection = stepDetector.detect(snapshot.windows)
        else {
            hintController.close()
            return
        }

        detection.isRTL = snapshot.isRTL

        // The + menu isn't a window, so it's only known through menu tracking
        if detection.step == .add, menuTrackingObserver.isTracking, menuTrackingObserver.frontmostPID == snapshot.pid {
            detection.step = .chooseFromMenu
        }

        var reviewPhase: PermissionReviewTracker.Phase?
        if detection.step == .review {
            for event in events {
                reviewTracker.register(event, in: detection)
            }
            reviewPhase = reviewTracker.phase(for: detection, now: now)
        } else {
            reviewTracker.reset()
        }

        if detection.step == .authenticate {
            log.info("Reached the authentication prompt, ending the permission guide")
            stop()
            return
        }

        guard snapshot.isFrontmost else {
            hintController.close()
            return
        }

        hintController.open(stage: PermissionGuideStage(detection: detection, reviewPhase: reviewPhase))
    }
}
