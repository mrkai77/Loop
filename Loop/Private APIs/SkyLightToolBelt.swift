//
//  SkyLightToolBelt.swift
//  Loop
//
//  Created by Kai Azim on 2025-11-24.
//

import Scribe
import SwiftUI

/// A wrapper for functions defined in `SkyLightSymbolLoader`
@Loggable(style: .static)
enum SkyLightToolBelt {
    struct ManagedDisplay {
        let identifier: String
        let spaces: [ManagedSpace]
        let currentSpace: ManagedSpace

        var desktops: [ManagedSpace] {
            spaces.filter(\.isDesktop)
        }

        init?(dictionary: NSDictionary) {
            guard
                let identifier = dictionary["Display Identifier"] as? String,
                let spaces = (dictionary["Spaces"] as? [NSDictionary])?.compactMap({ ManagedSpace(dictionary: $0) }),
                let currentSpace = ManagedSpace(dictionary: dictionary["Current Space"] as? NSDictionary)
            else {
                return nil
            }

            self.identifier = identifier
            self.spaces = spaces
            self.currentSpace = currentSpace
        }
    }

    struct ManagedSpace: Equatable {
        let id: UInt64
        let managedID: UInt64
        let type: UInt64
        let uuid: UUID?

        var isDesktop: Bool {
            type == 0
        }
    }

    /// Brings the window’s owning process to the front using SkyLight APIs.
    /// - Parameters:
    ///   - windowID: The `CGWindowID` of the window to make the frontmost process.
    ///   - pid: The PID of the target window's owner process.
    /// - Returns: Whether this operation was successful.
    static func makeFrontProcess(windowID: CGWindowID, pid: pid_t) -> Bool {
        guard let SLPSSetFrontProcessWithOptions = SkyLightSymbolLoader.SLPSSetFrontProcessWithOptions else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return false
        }

        var psn = ProcessSerialNumber()
        let status = GetProcessForPID(pid, &psn)

        guard status == noErr else {
            log.error("Failed to get PSN: \(status)")
            return false
        }

        let cgStatus = SLPSSetFrontProcessWithOptions(
            &psn,
            windowID,
            kCPSUserGenerated
        )

        guard cgStatus == .success else {
            log.error("Failed to set frontmost process with status: \(cgStatus.rawValue)")
            return false
        }

        return true
    }

    /// Byte layout for the `CGSEventRecord` posted by `makeKeyWindow`.
    /// Offsets are from CGSInternal's CGSEvent.h:
    /// https://github.com/NUIKit/CGSInternal/blob/master/CGSEvent.h
    private enum MakeKeyWindowEvent {
        /// Allocated buffer size. The record itself remains `recordLength` bytes; the extra zeroed padding
        /// prevents WindowServer encoding from reading beyond the allocation on macOS 14.7.4 and later.
        /// See:
        /// https://github.com/karinushka/paneru/issues/123
        static let bufferSize = 0x100
        /// The record's declared length.
        static let lengthOffset = 0x04
        static let recordLength: UInt8 = 0xF8
        /// The `CGSEventType`, matching the public `CGEventType` values. A mouse-down is enough to make the
        /// window key; omitting mouse-up prevents the event from activating a control. Thanks to AltTab for
        /// testing this behavior:
        /// https://github.com/lwouis/alt-tab-macos/commit/ec30bb13084e68cb3cde32ec415fdba1fd92876e
        static let eventTypeOffset = 0x08
        static let leftMouseDown: UInt8 = 0x01 // kCGEventLeftMouseDown
        /// The window-relative event point. This must be finite: filling these bytes with `0xFF` produces NaN,
        /// which can terminate Chromium PWA app-shim Mojo connections (#1132). It must also be far from the
        /// frame, since we (and AltTab) found that `(-1, -1)` can land in the resize region on macOS 27 and expand the
        /// window. A far bottom-right point avoids both issues and favors less interactive content if an app clamps it.
        static let windowLocationOffset = 0x20
        static let offContentPoint = CGPoint(x: 300_000, y: 300_000)
        /// The target `CGWindowID`. The event is delivered by id, not by the point above.
        static let windowIdOffset = 0x3C
        /// Undocumented flag retained from the upstream implementations.
        static let unknownFlagOffset = 0x3A
        static let unknownFlagValue: UInt8 = 0x10
    }

    /// Makes a window key within its owning process by posting a synthetic left-mouse-down event.
    ///
    /// Derived from Hammerspoon / yabai / AltTab
    /// (https://github.com/Hammerspoon/hammerspoon/issues/370#issuecomment-545545468,
    /// https://github.com/lwouis/alt-tab-macos/commit/ec30bb13084e68cb3cde32ec415fdba1fd92876e).
    ///
    /// - Parameters:
    ///   - windowID: The `CGWindowID` of the window to focus.
    ///   - pid: The PID of the target window's owner process.
    /// - Returns: Whether this operation was successful.
    static func makeKeyWindow(windowID: CGWindowID, pid: pid_t) -> Bool {
        guard let SLPSPostEventRecordTo = SkyLightSymbolLoader.SLPSPostEventRecordTo else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return false
        }

        var wid = windowID
        var psn = ProcessSerialNumber()
        let status = GetProcessForPID(pid, &psn)

        guard status == noErr else {
            log.error("Failed to get PSN: \(status)")
            return false
        }

        var offContentPoint = MakeKeyWindowEvent.offContentPoint

        var bytes = [UInt8](repeating: 0, count: MakeKeyWindowEvent.bufferSize)
        bytes[MakeKeyWindowEvent.lengthOffset] = MakeKeyWindowEvent.recordLength
        bytes[MakeKeyWindowEvent.eventTypeOffset] = MakeKeyWindowEvent.leftMouseDown
        bytes[MakeKeyWindowEvent.unknownFlagOffset] = MakeKeyWindowEvent.unknownFlagValue
        memcpy(&bytes[MakeKeyWindowEvent.windowIdOffset], &wid, MemoryLayout<CGWindowID>.size)
        memcpy(&bytes[MakeKeyWindowEvent.windowLocationOffset], &offContentPoint, MemoryLayout<CGPoint>.size)

        let cgStatus = bytes.withUnsafeMutableBufferPointer { pointer in
            SLPSPostEventRecordTo(&psn, &pointer.baseAddress!.pointee)
        }

        guard cgStatus == .success else {
            log.error("Failed to post key-window event with status: \(cgStatus.rawValue)")
            return false
        }

        return true
    }

    /// Byte layout for the `CGSEventRecord` posted by `setWindowActive`.
    private enum WindowActivationEvent {
        static let bufferSize = MakeKeyWindowEvent.bufferSize
        static let lengthOffset = MakeKeyWindowEvent.lengthOffset
        static let recordLength = MakeKeyWindowEvent.recordLength
        static let eventTypeOffset = MakeKeyWindowEvent.eventTypeOffset
        /// Window activation event type, as used by yabai.
        static let windowActivation: UInt8 = 0x0D
        static let windowIdOffset = MakeKeyWindowEvent.windowIdOffset
        /// `0x01` activates the window, `0x02` deactivates it.
        static let activationStateOffset = 0x8A
        static let activate: UInt8 = 0x01
        static let deactivate: UInt8 = 0x02
    }

    /// Tells a window that it gained or lost activation within its owning process.
    ///
    /// When a window's app is already frontmost, `makeFrontProcess` and `makeKeyWindow` alone may not make it key
    /// (for example, Finder's Quick Look panel after clicking the Finder window behind it). Deactivating the current
    /// key window and then activating the target first lets them take effect.
    /// Derived from yabai's `window_manager_focus_window_without_raise`:
    /// https://github.com/koekeishiya/yabai/blob/b2dc8b4c892d74738a6e865d73048ed2dc3c9ed1/src/window_manager.c#L1293-L1322
    ///
    /// - Parameters:
    ///   - windowID: The `CGWindowID` of the window to activate or deactivate.
    ///   - pid: The PID of the window's owner process.
    ///   - isActive: Whether the window should become active.
    /// - Returns: Whether this operation was successful.
    @discardableResult
    static func setWindowActive(windowID: CGWindowID, pid: pid_t, isActive: Bool) -> Bool {
        guard let SLPSPostEventRecordTo = SkyLightSymbolLoader.SLPSPostEventRecordTo else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return false
        }

        var wid = windowID
        var psn = ProcessSerialNumber()
        let status = GetProcessForPID(pid, &psn)

        guard status == noErr else {
            log.error("Failed to get PSN: \(status)")
            return false
        }

        var bytes = [UInt8](repeating: 0, count: WindowActivationEvent.bufferSize)
        bytes[WindowActivationEvent.lengthOffset] = WindowActivationEvent.recordLength
        bytes[WindowActivationEvent.eventTypeOffset] = WindowActivationEvent.windowActivation
        bytes[WindowActivationEvent.activationStateOffset] = isActive ? WindowActivationEvent.activate : WindowActivationEvent.deactivate
        memcpy(&bytes[WindowActivationEvent.windowIdOffset], &wid, MemoryLayout<CGWindowID>.size)

        let cgStatus = bytes.withUnsafeMutableBufferPointer { pointer in
            SLPSPostEventRecordTo(&psn, &pointer.baseAddress!.pointee)
        }

        guard cgStatus == .success else {
            log.error("Failed to post window activation event with status: \(cgStatus.rawValue)")
            return false
        }

        return true
    }

    /// Sets the background blur radius of a window.
    ///
    /// You may need to call something like:
    /// ```swift
    /// window.backgroundColor = .white.withAlphaComponent(0.001)
    /// window.ignoresMouseEvents = false
    /// ```
    /// to restore pointer interaction with the window.
    ///
    /// - Parameters:
    ///   - windowID: The `CGWindowID` of the window to manipulate.
    ///   - radius: The desired blur radius.
    /// - Returns: Whether this operation was successful.
    static func setBackgroundBlur(windowID: CGWindowID, radius: Int) {
        guard let SLSDefaultConnectionForThread = SkyLightSymbolLoader.SLSDefaultConnectionForThread,
              let SLSSetWindowBackgroundBlurRadius = SkyLightSymbolLoader.SLSSetWindowBackgroundBlurRadius
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return
        }

        let cid = SLSDefaultConnectionForThread()
        let status = SLSSetWindowBackgroundBlurRadius(
            cid,
            windowID,
            radius
        )

        if status != noErr {
            log.error("Failed to set window background blur radius")
        }
    }

    /// Returns the display ID containing the given point, using the same tie-breaking
    /// WindowServer uses at display boundaries.
    /// - Parameter cgPoint: The point in the CoreGraphics coordinate system.
    /// - Returns: The matching `CGDirectDisplayID`, or `nil` if the point isn't on any managed display.
    static func bestManagedDisplayID(forCGPoint cgPoint: CGPoint) -> CGDirectDisplayID? {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSCopyBestManagedDisplayForPoint = SkyLightSymbolLoader.SLSCopyBestManagedDisplayForPoint
        else {
            return nil
        }

        guard let uuidString = SLSCopyBestManagedDisplayForPoint(SLSMainConnectionID(), cgPoint)?.takeRetainedValue(),
              let uuid = CFUUIDCreateFromString(nil, uuidString)
        else {
            return nil
        }

        let displayID = CGDisplayGetDisplayIDFromUUID(uuid)
        return displayID != 0 ? displayID : nil
    }

    /// Finds the topmost window at a given screen position.
    /// Child windows, such as an overlay an app draws over its own window, resolve to the window they belong to.
    /// - Parameter position: The screen position to check.
    /// - Returns: The `CGWindowID` of the window at the position, or `nil` if none found.
    static func windowIDAtPosition(_ position: CGPoint) -> CGWindowID? {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSFindWindowByGeometry = SkyLightSymbolLoader.SLSFindWindowByGeometry
        else {
            return nil
        }

        let cid = SLSMainConnectionID()
        var screenPoint = position
        var windowPoint = CGPoint.zero
        var hitWindowID: CGWindowID = 0
        var windowCID: Int32 = 0

        let status = SLSFindWindowByGeometry(cid, 0, 1, 0, &screenPoint, &windowPoint, &hitWindowID, &windowCID)
        guard status == .success else { return nil }

        return hitWindowID != 0 ? topLevelWindowID(of: hitWindowID) : nil
    }

    /// Follows a window's parents up to the top-level window it belongs to.
    /// - Parameter windowID: The `CGWindowID` to resolve.
    /// - Returns: The top-level `CGWindowID`, or `windowID` itself if it has no parent or the lookup failed.
    private static func topLevelWindowID(of windowID: CGWindowID) -> CGWindowID {
        guard let SLSWindowQueryWindows = SkyLightSymbolLoader.SLSWindowQueryWindows,
              let SLSWindowQueryResultCopyWindows = SkyLightSymbolLoader.SLSWindowQueryResultCopyWindows,
              let SLSWindowIteratorAdvance = SkyLightSymbolLoader.SLSWindowIteratorAdvance,
              let SLSWindowIteratorGetParentID = SkyLightSymbolLoader.SLSWindowIteratorGetParentID,
              let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return windowID
        }

        let cid = SLSMainConnectionID()
        var currentWindowID = windowID
        var visited: Set<CGWindowID> = []

        while visited.insert(currentWindowID).inserted {
            let query = SLSWindowQueryWindows(cid, [currentWindowID] as CFArray, 0)
            let iterator = SLSWindowQueryResultCopyWindows(query)
            guard SLSWindowIteratorAdvance(iterator) else { break }

            let parentWindowID = SLSWindowIteratorGetParentID(iterator)
            guard parentWindowID != 0 else { break }
            currentWindowID = parentWindowID
        }

        return currentWindowID
    }

    /// Checks whether a specific window has valid SkyLight tags and no parent window.
    static func areWindowTagsValid(windowID: CGWindowID) -> Bool {
        guard let SLSWindowQueryWindows = SkyLightSymbolLoader.SLSWindowQueryWindows,
              let SLSWindowQueryResultCopyWindows = SkyLightSymbolLoader.SLSWindowQueryResultCopyWindows,
              let SLSWindowIteratorAdvance = SkyLightSymbolLoader.SLSWindowIteratorAdvance,
              let SLSWindowIteratorGetWindowID = SkyLightSymbolLoader.SLSWindowIteratorGetWindowID,
              let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID
        else {
            log.error("Failed to load symbols in \(#function)")
            return false
        }

        let query = SLSWindowQueryWindows(SLSMainConnectionID(), [windowID] as CFArray, 0)
        let iterator = SLSWindowQueryResultCopyWindows(query)

        while SLSWindowIteratorAdvance(iterator) {
            guard SLSWindowIteratorGetWindowID(iterator) == windowID else { continue }
            return areWindowTagsValid(iterator)
        }

        return false
    }

    /// Captures images for each of the windows that are passed in.
    /// - Parameter windowIDs: The `CGWindowID`s for each of the windows to capture.
    /// - Returns: An array of `CGImage`s for each window, in the same order as the windows that were passed in.
    static func captureWindowList(windowIDs: [CGWindowID]) -> [CGImage] {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSHWCaptureWindowList = SkyLightSymbolLoader.SLSHWCaptureWindowList
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return []
        }

        var captureWindowIDs = windowIDs
        let options: SLSWindowCaptureOptions = [.ignoreGlobalClipShape, .bestResolution, .fullSize]

        let cid = SLSMainConnectionID()
        let images = SLSHWCaptureWindowList(
            cid,
            &captureWindowIDs,
            captureWindowIDs.count,
            options.rawValue
        ).takeRetainedValue() as! [CGImage]

        return images
    }

    /// Retrieves the CGWindowLevel for a specific window.
    /// - Parameter windowID: The `CGWindowID` of the window to query.
    /// - Returns: The window's level, or `nil` if the lookup failed.
    static func getWindowLevel(windowID: CGWindowID) -> CGWindowLevel? {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSGetWindowLevel = SkyLightSymbolLoader.SLSGetWindowLevel
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        var level: Int32 = 0
        let status = SLSGetWindowLevel(SLSMainConnectionID(), windowID, &level)

        guard status == .success else {
            log.error("Failed to get window level for \(windowID): \(status.rawValue)")
            return nil
        }

        return level
    }

    /// Moves the window to a Mission Control desktop space.
    /// - Parameters:
    ///   - windowID: The `CGWindowID` of the window to move.
    ///   - spaceID: The target managed space id64.
    /// - Returns: Whether the window is on, or was moved to, the target space.
    @available(macOS 14.0, *)
    @discardableResult
    static func moveWindow(_ windowID: CGWindowID, toSpace spaceID: UInt64) -> Bool {
        if copySpaces(forWindows: [windowID]).contains(spaceID) {
            return true
        }

        let moved = SkyLightBridgedSPI.moveWindow(windowID, toSpace: spaceID)
        if !moved {
            log.error("SkyLight bridged window movement is unavailable")
        }

        return moved
    }

    /// Returns the id of the active space, or `nil` if SkyLight cannot resolve it.
    static func activeSpaceID() -> UInt64? {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSGetActiveSpace = SkyLightSymbolLoader.SLSGetActiveSpace
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        let spaceID = SLSGetActiveSpace(SLSMainConnectionID())
        return spaceID == 0 ? nil : spaceID
    }

    /// Returns all managed displays and their spaces in Mission Control order.
    static func copyDisplaysWithSpaces() -> [ManagedDisplay] {
        // WindowManager rejects the bridged operation on macOS 27.3, so try the plain call first
        if let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
           let SLSCopyManagedDisplaySpaces = SkyLightSymbolLoader.SLSCopyManagedDisplaySpaces,
           let result = SLSCopyManagedDisplaySpaces(SLSMainConnectionID())?.takeRetainedValue() as? [NSDictionary] {
            return result.compactMap(ManagedDisplay.init(dictionary:))
        }

        guard #available(macOS 14.0, *), let result = SkyLightBridgedSPI.copyManagedDisplaySpaces() else {
            log.error("SkyLight display space lookup is unavailable")
            return []
        }

        return result.compactMap(ManagedDisplay.init(dictionary:))
    }

    /// Returns the display whose spaces include the given space.
    static func copyDisplay(containing spaceID: UInt64) -> ManagedDisplay? {
        copyDisplaysWithSpaces().first { display in
            display.spaces.contains { $0.id == spaceID }
        }
    }

    /// Returns the largest number of regular desktop spaces on any managed display.
    static func maximumDesktopCount() -> Int {
        copyDisplaysWithSpaces()
            .map(\.desktops.count)
            .max() ?? 0
    }

    /// Returns the managed space ids for the given windows.
    static func copySpaces(forWindows windowIDs: [CGWindowID]) -> [UInt64] {
        // WindowManager rejects the bridged operation on macOS 27.3, so try the plain call first
        if let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
           let SLSCopySpacesForWindows = SkyLightSymbolLoader.SLSCopySpacesForWindows,
           let result = SLSCopySpacesForWindows(
               SLSMainConnectionID(),
               SLSSpaceMask.allManaged.rawValue,
               windowIDs.map { NSNumber(value: $0) } as CFArray
           )?.takeRetainedValue() as? [NSNumber] {
            return result.map(\.uint64Value)
        }

        guard #available(macOS 14.0, *), let numbers = SkyLightBridgedSPI.copySpaces(forWindows: windowIDs, options: .allManaged) else {
            log.error("SkyLight window space lookup is unavailable")
            return []
        }

        return numbers.map { UInt64(truncating: $0) }
    }

    /// Returns the first managed space id for a window, or `nil` if SkyLight cannot resolve it.
    static func copySpace(forWindow windowID: CGWindowID) -> UInt64? {
        let spaceID = copySpaces(forWindows: [windowID]).first ?? 0
        return spaceID == 0 ? nil : spaceID
    }

    /// Returns the UUID of the display showing the active menu bar, or `nil` if SkyLight cannot resolve it.
    static func activeMenuBarDisplayIdentifier() -> String? {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSCopyActiveMenuBarDisplayIdentifier = SkyLightSymbolLoader.SLSCopyActiveMenuBarDisplayIdentifier
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        return SLSCopyActiveMenuBarDisplayIdentifier(SLSMainConnectionID())?.takeRetainedValue() as String?
    }

    /// A Mission Control shortcut, by its symbolic hotkey ID.
    enum SymbolicHotKey: Int32 {
        case moveLeftASpace = 79
        case moveRightASpace = 81
        case switchToDesktop1 = 118, switchToDesktop2, switchToDesktop3, switchToDesktop4,
             switchToDesktop5, switchToDesktop6, switchToDesktop7, switchToDesktop8,
             switchToDesktop9, switchToDesktop10, switchToDesktop11, switchToDesktop12,
             switchToDesktop13, switchToDesktop14, switchToDesktop15, switchToDesktop16

        /// Nil outside desktops 1–16
        init?(desktopNumber: Int) {
            guard (1...16).contains(desktopNumber) else { return nil }
            self.init(rawValue: Int32(117 + desktopNumber))
        }
    }

    /// Returns the key and modifiers bound to a symbolic hotkey, or `nil` if it has no binding.
    static func symbolicHotKey(_ hotKey: SymbolicHotKey) -> (key: CGKeyCode, flags: CGEventFlags)? {
        guard let SLSGetSymbolicHotKeyValue = SkyLightSymbolLoader.SLSGetSymbolicHotKeyValue else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        var character: UInt16 = 0
        var keyCode: UInt16 = 0
        var modifiers: UInt32 = 0
        guard SLSGetSymbolicHotKeyValue(hotKey.rawValue, &character, &keyCode, &modifiers) == .success,
              keyCode != .max,
              modifiers != 0
        else {
            return nil
        }

        return (CGKeyCode(keyCode), CGEventFlags(rawValue: UInt64(modifiers)))
    }

    /// Whether a symbolic hotkey is enabled in System Settings, or `nil` if SkyLight cannot resolve it.
    static func isSymbolicHotKeyEnabled(_ hotKey: SymbolicHotKey) -> Bool? {
        guard let SLSIsSymbolicHotKeyEnabled = SkyLightSymbolLoader.SLSIsSymbolicHotKeyEnabled else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        return SLSIsSymbolicHotKeyEnabled(hotKey.rawValue)
    }

    /// - Returns: Whether this operation was successful.
    static func setSymbolicHotKey(_ hotKey: SymbolicHotKey, enabled: Bool) -> Bool {
        guard let SLSSetSymbolicHotKeyEnabled = SkyLightSymbolLoader.SLSSetSymbolicHotKeyEnabled else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return false
        }

        return SLSSetSymbolicHotKeyEnabled(hotKey.rawValue, enabled) == .success
    }

    /// Serializes an event, including fields `CGEvent` doesn't expose.
    static func eventData(for event: CGEvent) -> Data? {
        guard let SLEventCreateData = SkyLightSymbolLoader.SLEventCreateData else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        return SLEventCreateData(nil, event)?.takeRetainedValue() as Data?
    }

    /// Creates an event from data made by `eventData(for:)`.
    static func event(from data: Data) -> CGEvent? {
        guard let SLEventCreateFromData = SkyLightSymbolLoader.SLEventCreateFromData else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        return SLEventCreateFromData(nil, data as CFData)?.takeRetainedValue()
    }

    /// Resolves the desktop space adjacent to the window's current desktop.
    /// - Parameters:
    ///   - windowID: The target window.
    ///   - offset: `-1` for previous desktop, `1` for next desktop.
    static func desktopSpace(forWindow windowID: CGWindowID, offset: Int) -> ManagedSpace? {
        guard offset != 0,
              let currentSpaceID = copySpace(forWindow: windowID),
              let display = copyDisplay(containing: currentSpaceID)
        else {
            return nil
        }

        let desktops = display.desktops
        guard let currentIndex = desktops.firstIndex(where: { $0.id == currentSpaceID }) else {
            log.error("Window \(windowID) is not on a regular desktop space")
            return nil
        }

        let targetIndex = currentIndex + offset
        guard desktops.indices.contains(targetIndex) else {
            return nil
        }

        return desktops[targetIndex]
    }

    /// Resolves a 1-based desktop number on the display hosting the window's current space.
    static func desktopSpace(forWindow windowID: CGWindowID, desktopNumber: UInt) -> ManagedSpace? {
        guard desktopNumber > 0,
              let currentSpaceID = copySpace(forWindow: windowID),
              let display = copyDisplay(containing: currentSpaceID)
        else {
            return nil
        }

        let desktops = display.desktops
        let targetIndex = Int(desktopNumber - 1)

        guard desktops.indices.contains(targetIndex) else {
            return nil
        }

        return desktops[targetIndex]
    }

    /// Retrieves the corner radii for a specific window.
    /// - Parameter windowID: The `CGWindowID` of the window
    /// - Returns: The corner radii of the window if the operation was successful, or `nil` otherwise.
    @available(macOS 26.0, *)
    static func getCornerRadii(windowID: CGWindowID) -> RectangleCornerRadii? {
        guard let SLSMainConnectionID = SkyLightSymbolLoader.SLSMainConnectionID,
              let SLSWindowQueryWindows = SkyLightSymbolLoader.SLSWindowQueryWindows,
              let SLSWindowQueryResultCopyWindows = SkyLightSymbolLoader.SLSWindowQueryResultCopyWindows,
              let SLSWindowIteratorAdvance = SkyLightSymbolLoader.SLSWindowIteratorAdvance,
              let SLSWindowIteratorGetWindowID = SkyLightSymbolLoader.SLSWindowIteratorGetWindowID,
              let SLSWindowIteratorGetResolvedCornerRadii = SkyLightSymbolLoader.SLSWindowIteratorGetResolvedCornerRadii
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return nil
        }

        let windowIDsCFArray: CFArray = [windowID] as CFArray

        let cid = SLSMainConnectionID()
        let query = SLSWindowQueryWindows(cid, windowIDsCFArray, 0)
        let iterator = SLSWindowQueryResultCopyWindows(query)

        while SLSWindowIteratorAdvance(iterator) {
            guard areWindowTagsValid(iterator), SLSWindowIteratorGetWindowID(iterator) == windowID else {
                continue
            }

            guard let cornerRadii = SLSWindowIteratorGetResolvedCornerRadii(iterator, windowID).takeRetainedValue() as? [CGFloat],
                  cornerRadii.count == 4
            else {
                return nil
            }

            return RectangleCornerRadii(
                topLeading: cornerRadii[0],
                bottomLeading: cornerRadii[3],
                bottomTrailing: cornerRadii[2],
                topTrailing: cornerRadii[1]
            )
        }

        return nil
    }

    /// Forces the system to re-resolve icon appearance variants by flushing the Dock's icon cache.
    /// Re-saves the current `SLSIconAppearanceConfiguration`, causing the Dock to re-read the
    /// bundle's `.icon` file (which supports light/dark/clear variants).
    /// https://www.granola.ai/blog/so-you-think-its-easy-to-change-an-app-icon
    static func refreshIconAppearanceCache() {
        guard let cls = NSClassFromString("SLSIconAppearanceConfiguration") as? NSObject.Type else {
            log.error("SLSIconAppearanceConfiguration class not found")
            return
        }

        let fetchSelector = NSSelectorFromString("fetchCurrentIconAppearanceConfiguration")
        guard cls.responds(to: fetchSelector),
              let config = cls.perform(fetchSelector)?.takeUnretainedValue() as? NSObject else {
            log.error("Failed to fetch icon appearance configuration")
            return
        }

        let saveSelector = NSSelectorFromString("save")
        guard config.responds(to: saveSelector) else {
            log.error("Icon appearance configuration does not respond to save")
            return
        }

        config.perform(saveSelector)
    }

    /// Checks if the current window in an `SLSWindowIterator` has valid tags and no parent window.
    /// - Parameter iterator: The `SLSWindowIterator` object
    /// - Returns: Whether this window is valid.
    private static func areWindowTagsValid(_ iterator: CFTypeRef) -> Bool {
        guard let SLSWindowIteratorGetParentID = SkyLightSymbolLoader.SLSWindowIteratorGetParentID,
              let SLSWindowIteratorGetTags = SkyLightSymbolLoader.SLSWindowIteratorGetTags
        else {
            log.error("Failed to load SkyLight symbols in \(#function)")
            return false
        }

        let parentWindowID: CGWindowID = SLSWindowIteratorGetParentID(iterator)

        guard parentWindowID == 0 else {
            return false
        }

        let tags = SLSWindowTags(rawValue: SLSWindowIteratorGetTags(iterator))
        return tags.contains(.document) || tags.contains(.floating)
    }
}

extension SkyLightToolBelt.ManagedSpace {
    init?(dictionary: NSDictionary?) {
        guard
            let dictionary,
            let id = dictionary["id64"] as? UInt64,
            let managedID = dictionary["ManagedSpaceID"] as? UInt64,
            let type = dictionary["type"] as? UInt64
        else {
            return nil
        }

        self.id = id
        self.managedID = managedID
        self.type = type
        self.uuid = UUID(uuidString: dictionary["uuid"] as? String ?? "")
    }
}
