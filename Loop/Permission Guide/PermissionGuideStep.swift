//
//  PermissionGuideStep.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import CoreGraphics

/// A step of granting System & App Protection Override in System Settings, on macOS 27.3 and later.
enum PermissionGuideStep: String {
    /// The pane is showing, and the user needs to click + below the list.
    case add
    /// The + menu is open. It isn't a window, so this comes from `MenuTrackingObserver`.
    case chooseFromMenu
    /// The app picker is open.
    case selectApp
    /// The sheet offering Override System Protections or Choose Apps.
    case override
    /// The sheet listing every permission, each with an OK button.
    case review
    /// The Touch ID / password prompt, where the guide ends.
    case authenticate
    /// The app list reached through Choose Apps, which can't grant what Loop needs.
    case chooseApps
}

/// The step `PermissionGuideStepDetector` found, and the windows it's about, in Quartz coordinates.
struct PermissionGuideDetection: Equatable {
    var step: PermissionGuideStep
    /// The main window, the app picker, or a sheet, depending on the step.
    var anchor: CGRect
    var anchorID: CGWindowID
    var mainWindow: CGRect
    var isRTL = false
}

/// What the guide shows: the detected step, and which half of the review sheet the user is on.
struct PermissionGuideStage: Equatable {
    var detection: PermissionGuideDetection
    var reviewPhase: PermissionReviewTracker.Phase?

    var step: PermissionGuideStep {
        detection.step
    }

    var isAllowPhase: Bool {
        step == .review && reviewPhase == .allow
    }
}
