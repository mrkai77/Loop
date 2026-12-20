//
//  DockWindowMover.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import AppKit
import Scribe

@MainActor
@Loggable
final class DockWindowMover {
    static let shared = DockWindowMover()
    private(set) var isDragging = false
    private var lastCarry: Task<Bool, Never>?
    private var spaceChangeCount = 0
    private var observer: NSObjectProtocol?

    private init() {
        self.observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.spaceChangeCount += 1
            }
        }
    }

    nonisolated static func bridgedMoveAvailable(version: OperatingSystemVersion) -> Bool {
        version.majorVersion < 27 || (version.majorVersion == 27 && version.minorVersion < 3)
    }

    /// Numbered desktop shortcuts are only reliable with a single display
    nonisolated static func numberedShortcut(desktopNumber: Int?, displayCount: Int, isMenuBarDisplay: Bool, usable: Bool) -> SkyLightToolBelt.SymbolicHotKey? {
        guard displayCount == 1, isMenuBarDisplay, usable, let desktopNumber else { return nil }
        return SkyLightToolBelt.SymbolicHotKey(desktopNumber: desktopNumber)
    }

    private enum ShortcutResult {
        case unavailable
        case failed
        case switched
    }

    /// Moves a window to another desktop. On macOS 27.3 the Dock carries it there, switching desktops with it
    @available(macOS 14.0, *)
    func moveWindow(_ window: Window, toSpace spaceID: UInt64) async -> Bool {
        if Self.bridgedMoveAvailable(version: ProcessInfo.processInfo.operatingSystemVersion) {
            return SkyLightToolBelt.moveWindow(window.cgWindowID, toSpace: spaceID)
        }

        if SkyLightToolBelt.copySpaces(forWindows: [window.cgWindowID]).contains(spaceID) {
            return true
        }

        guard await carry(window.cgWindowID, toDesktop: spaceID) else { return false }

        // The Dock carries the window like a mouse drag, which leaves it without key focus on the new desktop
        await window.focus()
        return true
    }

    /// A newer move waits for the one in progress, which stops at its next desktop once cancelled
    private func carry(_ windowID: CGWindowID, toDesktop spaceID: UInt64) async -> Bool {
        let previous = lastCarry
        let request = Task {
            _ = await previous?.value
            return await performCarry(windowID, toDesktop: spaceID)
        }
        lastCarry = request
        return await withTaskCancellationHandler {
            await request.value
        } onCancel: {
            request.cancel()
        }
    }

    private func performCarry(_ windowID: CGWindowID, toDesktop spaceID: UInt64) async -> Bool {
        guard !Task.isCancelled, !isDragging, !MissionControl.isShowing else { return false }

        // Claim the mover first so no new instant switches queue up while waiting
        isDragging = true
        defer { isDragging = false }
        guard await SpaceSwitcher.shared.waitUntilSettled(),
              !Task.isCancelled, !MissionControl.isShowing else { return false }

        guard let display = SkyLightToolBelt.copyDisplay(containing: spaceID),
              let current = display.spaces.firstIndex(where: { $0.id == display.currentSpace.id }),
              let target = display.spaces.firstIndex(where: { $0.id == spaceID && $0.isDesktop }),
              CoreDockToolBelt.canDragWindows else { return false }
        if current == target {
            return SkyLightToolBelt.copySpaces(forWindows: [windowID]).contains(spaceID)
        }

        guard canSwitchOnDisplay(display) else {
            log.error("Cannot safely direct a native space shortcut to display \(display.identifier)")
            return false
        }
        guard await carry(windowID, display: display, spaceID: spaceID) else { return false }
        let moved = SkyLightToolBelt.copySpaces(forWindows: [windowID]).contains(spaceID)
        if !moved { log.error("Dock did not carry window to desktop \(spaceID)") }
        return moved
    }

    /// Native shortcuts act on either the cursor's display or the menu bar's, so both must be the target
    private func canSwitchOnDisplay(_ display: SkyLightToolBelt.ManagedDisplay) -> Bool {
        guard let active = SkyLightToolBelt.activeSpaceID(), display.currentSpace.id == active else { return false }
        if SkyLightToolBelt.copyDisplaysWithSpaces().count == 1 { return true }
        return SkyLightToolBelt.activeMenuBarDisplayIdentifier()?.caseInsensitiveCompare(display.identifier) == .orderedSame &&
            SpaceSwitcher.cursorDisplay(allowFallback: false)?.identifier == display.identifier
    }

    private func carry(_ windowID: CGWindowID, display: SkyLightToolBelt.ManagedDisplay, spaceID: UInt64) async -> Bool {
        guard !Task.isCancelled else { return false }
        let desktopNumber = display.desktops.firstIndex(where: { $0.id == spaceID }).map { $0 + 1 }
        let numberedHotKey = desktopNumber.flatMap(SkyLightToolBelt.SymbolicHotKey.init(desktopNumber:))
        let numbered = Self.numberedShortcut(
            desktopNumber: desktopNumber,
            displayCount: SkyLightToolBelt.copyDisplaysWithSpaces().count,
            isMenuBarDisplay: display.currentSpace.id == SkyLightToolBelt.activeSpaceID(),
            usable: numberedHotKey.flatMap(SkyLightToolBelt.symbolicHotKey) != nil
        )

        guard !Task.isCancelled else { return false }
        CoreDockToolBelt.beginDraggingWindow(windowID)
        defer {
            CoreDockToolBelt.endDraggingWindow(windowID)
        }

        if let numbered {
            switch await switchNatively(numbered, display: display, to: spaceID) {
            case .switched: return true
            case .failed:
                // The shortcut may still be animating, so don't send another
                log.error("Native desktop shortcut failed after posting")
                return false
            case .unavailable: break
            }
        }

        // Relative shortcuts also step through fullscreen spaces, so re-check the position before every press
        for _ in display.spaces {
            guard !Task.isCancelled,
                  let live = SkyLightToolBelt.copyDisplay(containing: spaceID),
                  live.identifier == display.identifier,
                  canSwitchOnDisplay(live),
                  let current = live.spaces.firstIndex(where: { $0.id == live.currentSpace.id }),
                  let target = live.spaces.firstIndex(where: { $0.id == spaceID }) else {
                log.error("Cannot safely resolve the display for a relative desktop shortcut")
                return false
            }
            if current == target { return true }
            let right = target > current
            let next = live.spaces[current + (right ? 1 : -1)].id
            guard await switchNatively(right ? .moveRightASpace : .moveLeftASpace, display: live, to: next) == .switched else {
                log.error("Native relative space shortcut failed")
                return false
            }
            if next == spaceID { return true }
        }
        log.error("Relative desktop shortcuts did not reach the destination")
        return false
    }

    /// Marks both events so Loop's own event tap ignores them
    nonisolated static func nativeShortcutEvents(key: CGKeyCode, flags: CGEventFlags) -> (down: CGEvent, up: CGEvent)? {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = flags
            event.markAsPostedByLoop()
        }
        return (down, up)
    }

    private func switchNatively(_ hotKey: SkyLightToolBelt.SymbolicHotKey, display: SkyLightToolBelt.ManagedDisplay, to spaceID: UInt64) async -> ShortcutResult {
        guard !Task.isCancelled, canSwitchOnDisplay(display) else { return .failed }
        guard let configuration = SkyLightToolBelt.symbolicHotKey(hotKey),
              let enabled = SkyLightToolBelt.isSymbolicHotKeyEnabled(hotKey),
              let events = Self.nativeShortcutEvents(key: configuration.key, flags: configuration.flags) else { return .unavailable }
        if !enabled, !SkyLightToolBelt.setSymbolicHotKey(hotKey, enabled: true) { return .unavailable }
        defer {
            if !enabled, !SkyLightToolBelt.setSymbolicHotKey(hotKey, enabled: false) {
                log.error("Could not restore disabled symbolic hotkey \(hotKey)")
            }
        }

        let startCount = spaceChangeCount

        guard !Task.isCancelled, let live = SkyLightToolBelt.copyDisplay(containing: spaceID),
              live.identifier == display.identifier, live.currentSpace.id == display.currentSpace.id,
              canSwitchOnDisplay(live) else { return .failed }
        events.down.post(tap: .cghidEventTap)
        events.up.post(tap: .cghidEventTap)

        // Wait for the space change and for the Dock animation to finish
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            if spaceChangeCount != startCount, SkyLightToolBelt.copyDisplaysWithSpaces().first(where: { $0.identifier == display.identifier })?.currentSpace.id == spaceID {
                return .switched
            }
            // The shortcut is already posted, so keep waiting even if cancelled, or the Dock could switch without the window
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
        }
        return .failed
    }
}
