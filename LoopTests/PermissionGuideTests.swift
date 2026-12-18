//
//  PermissionGuideTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-15.
//

import CoreGraphics
import Foundation
@testable import Loop
import Testing

/// Window frames as recorded on macOS 27.3, in Quartz coordinates: the main window, the override sheet that
/// grows into the review sheet, the password prompt and the app picker
private let main = SystemSettingsWindowReader.Window(id: 1, layer: 0, frame: CGRect(x: 489, y: 102, width: 740, height: 681))

private func sheet(_ id: UInt32, width: CGFloat, height: CGFloat) -> SystemSettingsWindowReader.Window {
    SystemSettingsWindowReader.Window(id: id, layer: 0, frame: CGRect(x: main.frame.midX - width / 2, y: 154, width: width, height: height))
}

private let picker = SystemSettingsWindowReader.Window(id: 2, layer: 8, frame: CGRect(x: 316, y: 170, width: 880, height: 448))

struct PermissionGuideStepDetectorTests {
    @Test func mainWindowAloneIsAdd() {
        var detector = PermissionGuideStepDetector()
        #expect(detector.detect([main])?.step == .add)
    }

    @Test func appPickerIsSelectApp() {
        var detector = PermissionGuideStepDetector()
        let detection = detector.detect([picker, main])
        #expect(detection?.step == .selectApp)
        #expect(detection?.anchorID == picker.id)
    }

    @Test func overrideSheetGrowsIntoTheReviewSheet() {
        var detector = PermissionGuideStepDetector()
        #expect(detector.detect([sheet(3, width: 540, height: 338), main])?.step == .override)
        #expect(detector.detect([sheet(3, width: 540, height: 712), main])?.step == .review)
    }

    @Test func passwordPromptIsAuthenticate() {
        var detector = PermissionGuideStepDetector()
        #expect(detector.detect([sheet(5, width: 260, height: 321), main])?.step == .authenticate)
    }

    @Test func smallSheetAfterASheetIsChooseApps() {
        var detector = PermissionGuideStepDetector()
        _ = detector.detect([sheet(3, width: 480, height: 320), main])
        #expect(detector.detect([sheet(6, width: 400, height: 290), main])?.step == .chooseApps)
    }

    @Test func returningToThePaneResetsSheetMemory() {
        var detector = PermissionGuideStepDetector()
        _ = detector.detect([sheet(3, width: 540, height: 338), main])
        #expect(detector.detect([main])?.step == .add)
        #expect(detector.detect([picker, main])?.step == .selectApp)
    }

    @Test func tinyAndOffLayerWindowsAreIgnored() {
        var detector = PermissionGuideStepDetector()
        let tooltip = SystemSettingsWindowReader.Window(id: 7, layer: 0, frame: CGRect(x: 0, y: 0, width: 120, height: 30))
        let overlay = SystemSettingsWindowReader.Window(id: 8, layer: 25, frame: CGRect(x: 0, y: 0, width: 600, height: 600))
        #expect(detector.detect([tooltip, overlay, main])?.step == .add)
    }
}

struct PermissionReviewTrackerTests {
    private let review = PermissionGuideDetection(step: .review, anchor: CGRect(x: 589, y: 154, width: 540, height: 712), anchorID: 4, mainWindow: main.frame)

    private func okClick(row: Int, at date: Date) -> GlobalInputPoller.Event {
        GlobalInputPoller.Event(kind: .click, location: CGPoint(x: review.anchor.maxX - 57, y: review.anchor.minY + 250 + CGFloat(row) * 90), date: date)
    }

    @Test func movesToAllowAfterFiveOKClicks() {
        var tracker = PermissionReviewTracker()
        let start = Date()
        #expect(tracker.phase(for: review, now: start) == .confirmPermissions)

        for row in 0 ..< 5 {
            tracker.register(okClick(row: row, at: start), in: review)
        }
        #expect(tracker.phase(for: review, now: start) == .allow)
    }

    @Test func movesToAllowEightSecondsAfterTheFirstOKClick() {
        var tracker = PermissionReviewTracker()
        let start = Date()
        _ = tracker.phase(for: review, now: start)
        tracker.register(okClick(row: 0, at: start), in: review)
        #expect(tracker.phase(for: review, now: start.addingTimeInterval(7.9)) == .confirmPermissions)
        #expect(tracker.phase(for: review, now: start.addingTimeInterval(8)) == .allow)
    }

    @Test func withoutAnOKClickItNeverMovesOn() {
        var tracker = PermissionReviewTracker()
        let start = Date()
        _ = tracker.phase(for: review, now: start)
        #expect(tracker.phase(for: review, now: start.addingTimeInterval(60)) == .confirmPermissions)
    }

    @Test func okColumnIsOnTheLeadingSideWhenSettingsIsRTL() {
        var mirrored = review
        mirrored.isRTL = true
        var tracker = PermissionReviewTracker()
        let start = Date()
        _ = tracker.phase(for: mirrored, now: start)
        tracker.register(GlobalInputPoller.Event(kind: .click, location: CGPoint(x: mirrored.anchor.minX + 57, y: mirrored.anchor.minY + 250), date: start), in: mirrored)
        tracker.register(okClick(row: 1, at: start), in: mirrored)
        #expect(tracker.okClicks == 1)
    }

    @Test func clicksOutsideTheOKColumnDontCount() {
        var tracker = PermissionReviewTracker()
        let start = Date()
        _ = tracker.phase(for: review, now: start)
        tracker.register(GlobalInputPoller.Event(kind: .click, location: CGPoint(x: review.anchor.minX + 100, y: review.anchor.minY + 250), date: start), in: review)
        #expect(tracker.okClicks == 0)
    }
}

struct PermissionHintLayoutTests {
    private let bounds = CGRect(x: 0, y: 0, width: 1512, height: 993)
    private let card = CGSize(width: 300, height: 90)

    @Test func cardBesideTheAllowButtonFallsBackToTheOtherSide() {
        let sheet = CGRect(x: 40, y: 150, width: 540, height: 712)
        let origin = PermissionHintLayout.origin(for: .leadingAlignedBottom(sheet), card: card, in: bounds)
        #expect(origin.x == sheet.maxX + PermissionHintLayout.gap)
        #expect(origin.y == sheet.maxY - card.height)
    }

    @Test func cardBesideTheAllowButtonPrefersTheRightWhenRTL() {
        let sheet = CGRect(x: 400, y: 150, width: 540, height: 712)
        let origin = PermissionHintLayout.origin(for: .leadingAlignedBottom(sheet), card: card, in: bounds, isRTL: true)
        #expect(origin.x == sheet.maxX + PermissionHintLayout.gap)
    }

    @Test func cardUnderTheOverrideButtonAlignsToTheTrailingEdgeWhenRTL() {
        let sheet = CGRect(x: 400, y: 150, width: 540, height: 338)
        let origin = PermissionHintLayout.origin(for: .belowLeading(sheet), card: card, in: bounds, isRTL: true)
        #expect(origin.x == sheet.maxX - card.width)
    }

    @Test func cardUnderAWindowOverlapsItBeforeFlippingAbove() {
        let window = CGRect(x: 400, y: 200, width: 740, height: 681)
        let origin = PermissionHintLayout.origin(for: .below(window), card: card, in: bounds)
        // 993 - 12 - 90 = 891, within 24pt of the window's bottom edge at 881
        #expect(origin.y == 891)
    }
}
