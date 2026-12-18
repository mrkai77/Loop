//
//  SystemSettingsWindowReader.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import AppKit

/// Reads System Settings' on-screen windows, in Quartz coordinates.
/// Window frames, layers and owners need no permission, which lets the guide run before Loop has access.
enum SystemSettingsWindowReader {
    struct Window: Equatable {
        var id: CGWindowID
        var layer: Int
        var frame: CGRect
    }

    struct Snapshot: Equatable {
        var pid: pid_t
        var isFrontmost: Bool
        /// Whether System Settings is mirrored, which moves its buttons and the + below the list to the other side.
        var isRTL: Bool
        var windows: [Window]
    }

    static let bundleIdentifier = "com.apple.systempreferences"

    /// On macOS 27.3, this opens the System & App Protection Override pane.
    static let protectionOverridePaneURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility")!

    static func snapshot() -> Snapshot? {
        guard
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first,
            let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else {
            return nil
        }

        let pid = app.processIdentifier
        let windows: [Window] = entries.compactMap { entry in
            guard
                (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else {
                return nil
            }

            return Window(id: id, layer: layer, frame: frame)
        }

        return Snapshot(
            pid: pid,
            isFrontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            isRTL: isRTL(app),
            windows: windows
        )
    }

    /// System Settings follows its own language, which can differ from Loop's.
    private static func isRTL(_ app: NSRunningApplication) -> Bool {
        guard
            let url = app.bundleURL,
            let bundle = Bundle(url: url),
            let languages = CFPreferencesCopyAppValue("AppleLanguages" as CFString, bundleIdentifier as CFString) as? [String],
            let language = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: languages).first
        else {
            return false
        }

        return Locale.Language(identifier: language).characterDirection == .rightToLeft
    }
}

// MARK: - Sheet landmarks

/// Positions inside System Settings' sheets, relative to the sheet's frame.
/// Sheets have fixed layouts, unlike the main window, whose + button moves with the length of the app list.
extension SystemSettingsWindowReader {
    /// The scrolling list of permissions in the review sheet.
    static func reviewPermissionList(in sheet: CGRect) -> CGRect {
        CGRect(
            x: sheet.minX + 16,
            y: sheet.minY + 170,
            width: sheet.width - 32,
            height: max(0, sheet.height - 170 - 80)
        )
    }

    /// Whether a point is on the review sheet's column of OK and Undo buttons, at its trailing edge.
    static func isInOKColumn(_ point: CGPoint, sheet: CGRect, isRTL: Bool) -> Bool {
        let columnX = isRTL ? sheet.minX + 57 : sheet.maxX - 57
        return abs(point.x - columnX) <= 40
            && point.y > sheet.minY + 150
            && point.y < sheet.maxY - 70
    }
}
