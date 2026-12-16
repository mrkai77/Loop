//
//  PermissionGuideStepDetector.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import CoreGraphics

/// Works out the current step from System Settings' window frames.
///
/// Sheets are separate windows centered on the main window, and each step's sheet has its own size.
/// The thresholds were checked against window frames recorded on macOS 27.3.
struct PermissionGuideStepDetector {
    struct Thresholds {
        var layers: Set<Int> = [0, 8]
        /// Shorter windows, like tooltips, are ignored.
        var minimumHeight: CGFloat = 100
        var centerTolerance: CGFloat = 8
        /// Centered sheets narrower than this are the authentication prompt.
        var authenticateMaxWidth: CGFloat = 400
        /// Once a sheet has been seen, a centered sheet up to this size is the Choose Apps list.
        var chooseAppsMaxSize = CGSize(width: 500, height: 300)
        /// The override sheet turns into the review sheet by growing at least this much, or this tall.
        var reviewGrowth: CGFloat = 1.4
        var reviewMinimumHeight: CGFloat = 600
    }

    var thresholds = Thresholds()
    private var mainWindowID: CGWindowID?
    private var sawSheet = false
    private var firstSheetHeights: [CGWindowID: CGFloat] = [:]

    mutating func reset() {
        mainWindowID = nil
        sawSheet = false
        firstSheetHeights = [:]
    }

    mutating func detect(_ windows: [SystemSettingsWindowReader.Window]) -> PermissionGuideDetection? {
        let candidates = windows.filter {
            thresholds.layers.contains($0.layer) && $0.frame.height >= thresholds.minimumHeight
        }

        // Remember the main window, since a sheet can be larger than it
        guard let mainWindow = candidates.first(where: { $0.id == mainWindowID })
            ?? candidates.max(by: { $0.frame.size.area < $1.frame.size.area })
        else {
            return nil
        }
        mainWindowID = mainWindow.id

        var otherWindow: SystemSettingsWindowReader.Window?
        var largeSheet: SystemSettingsWindowReader.Window?
        var narrowSheet: SystemSettingsWindowReader.Window?
        var smallSheet: SystemSettingsWindowReader.Window?

        for window in candidates where window.id != mainWindow.id {
            let isCentered = abs(window.frame.midX - mainWindow.frame.midX) <= thresholds.centerTolerance
                && window.frame.minY >= mainWindow.frame.minY

            if !isCentered {
                otherWindow = otherWindow ?? window
            } else if window.frame.width < thresholds.authenticateMaxWidth {
                narrowSheet = narrowSheet ?? window
            } else if sawSheet,
                      window.frame.width <= thresholds.chooseAppsMaxSize.width,
                      window.frame.height <= thresholds.chooseAppsMaxSize.height {
                smallSheet = smallSheet ?? window
            } else {
                largeSheet = largeSheet ?? window
            }
        }

        if let largeSheet {
            sawSheet = true
            firstSheetHeights[largeSheet.id] = firstSheetHeights[largeSheet.id] ?? largeSheet.frame.height
        }

        func detection(_ step: PermissionGuideStep, _ window: SystemSettingsWindowReader.Window) -> PermissionGuideDetection {
            PermissionGuideDetection(step: step, anchor: window.frame, anchorID: window.id, mainWindow: mainWindow.frame)
        }

        if let narrowSheet {
            return detection(.authenticate, narrowSheet)
        }

        if let smallSheet {
            return detection(.chooseApps, smallSheet)
        }

        if let largeSheet {
            let height = largeSheet.frame.height
            let firstHeight = firstSheetHeights[largeSheet.id] ?? height
            let isReview = height >= thresholds.reviewMinimumHeight || height >= firstHeight * thresholds.reviewGrowth
            return detection(isReview ? .review : .override, largeSheet)
        }

        if let otherWindow {
            return detection(sawSheet ? .chooseApps : .selectApp, otherWindow)
        }

        sawSheet = false
        return detection(.add, mainWindow)
    }
}
