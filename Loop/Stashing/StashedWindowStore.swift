//
//  StashedWindowStore.swift
//  Loop
//
//  Created by Guillaume Clédat on 28/05/2025.
//

import Defaults
import Foundation
import Scribe
import SwiftUI

@MainActor
protocol StashedWindowsStoreDelegate: AnyObject {
    var stashedWindowVisiblePadding: CGFloat { get }
    func onStashedWindowsRestored()
}

/// Keep the stashed windows and the revealed window ids both in memory and in Defaults.
/// Restore windows stashed from a previous session.
@Loggable
@MainActor
final class StashedWindowsStore {
    weak var delegate: StashedWindowsStoreDelegate?

    private(set) var stashed: [CGWindowID: StashedWindowInfo] = [:]
    private(set) var revealed: Set<CGWindowID> = []

    /// Hold data from `Defaults[.stashManagerStashedWindows]` for windows that failed to be restored.
    private var failedToRestore: [CGWindowID: WindowAction] = [:]
    private var spaceObserverTask: Task<(), Never>?

    // MARK: - Public methods

    func restore() async {
        await restoreStashedWindows()
    }

    func isWindowRevealed(_ id: CGWindowID) -> Bool {
        revealed.contains(id)
    }

    func markWindowAsRevealed(_ id: CGWindowID) {
        revealed.insert(id)
    }

    func markWindowAsHidden(_ id: CGWindowID) {
        revealed.remove(id)
    }

    /// Return the stashed window that match the given `action` and `screen`
    func stashedWindow(for action: WindowAction, on screen: NSScreen, inSpace spaceID: UInt64? = SkyLightToolBelt.activeSpaceID()) -> StashedWindowInfo? {
        stashed.values.first {
            $0.action.stashID == action.stashID
                && $0.screen.isSameScreen(screen)
                && StashSpaceMatcher.matches(SkyLightToolBelt.copySpaces(forWindows: [$0.window.cgWindowID]), spaceID)
        }
    }

    func setStashedWindow(cgWindowID: CGWindowID, to window: StashedWindowInfo?) {
        guard stashed[cgWindowID] != window || (window == nil && failedToRestore[cgWindowID] != nil) else {
            return
        }

        stashed[cgWindowID] = window
        if window == nil {
            failedToRestore.removeValue(forKey: cgWindowID)
        }

        // Save the original stash ID so links can find the window after a restart
        Defaults[.stashManagerStashedWindows] = Self.persistedActions(stashed: stashed, pending: failedToRestore)
        log.info("Persisted stashed windows (count: \(stashed.count))")
    }

    // MARK: Private methods

    private func restoreStashedWindows() async {
        let windows = WindowUtility.windowList()
        let defaultStashedWindows = Defaults[.stashManagerStashedWindows]
        let visibleWindowIDs = Set(windows.map(\.cgWindowID))
        var restoredStashedWindows: [CGWindowID: StashedWindowInfo] = [:]

        for (windowId, direction) in defaultStashedWindows {
            if !visibleWindowIDs.contains(windowId), Self.isConfirmedMissing(windowId) {
                log.info("Dropping persisted stash for missing window \(windowId).")
                continue
            }

            guard let stashedWindow = await getStashedWindow(for: windowId, in: windows, action: direction) else {
                failedToRestore[windowId] = direction
                continue
            }

            restoredStashedWindows[windowId] = stashedWindow
        }

        if !restoredStashedWindows.isEmpty {
            stashed = restoredStashedWindows
            log.info("\(restoredStashedWindows.count) stashed window restored.")
            delegate?.onStashedWindowsRestored()
        }

        Defaults[.stashManagerStashedWindows] = Self.persistedActions(stashed: restoredStashedWindows, pending: failedToRestore)

        if !failedToRestore.isEmpty {
            log.error("Failed to restore \(failedToRestore.count) window(s).")

            // Window restoration usually fail because the window is on another space and will
            // not be returned by WindowEngine.windowList until the user goes to that space.
            spaceObserverTask = Task { [weak self] in
                let notifications = NSWorkspace.shared.notificationCenter.notifications(
                    named: NSWorkspace.activeSpaceDidChangeNotification
                )

                for await _ in notifications {
                    guard !Task.isCancelled else { return }
                    await self?.onSpaceChanged()
                }
            }
        }
    }

    private func onSpaceChanged() async {
        let windows = WindowUtility.windowList()
        var restored = 0

        let visibleWindowIDs = Set(windows.map(\.cgWindowID))
        let previousPending = failedToRestore
        failedToRestore = failedToRestore.filter { visibleWindowIDs.contains($0.key) || !Self.isConfirmedMissing($0.key) }
        let removedMissingWindows = failedToRestore.count != previousPending.count

        log.info("Space changed. Attempting to restore windows.")

        for (windowId, direction) in failedToRestore {
            guard let stashedWindow = await getStashedWindow(for: windowId, in: windows, action: direction) else {
                continue
            }

            guard failedToRestore[windowId] == direction, stashed[windowId] == nil else { continue }
            stashed[windowId] = stashedWindow
            failedToRestore.removeValue(forKey: windowId)
            restored += 1
        }

        if restored > 0 || removedMissingWindows {
            Defaults[.stashManagerStashedWindows] = Self.persistedActions(stashed: stashed, pending: failedToRestore)
        }

        if restored > 0 {
            delegate?.onStashedWindowsRestored()
        }

        if failedToRestore.isEmpty {
            spaceObserverTask?.cancel()
            spaceObserverTask = nil
        }
    }

    /// An empty SLS result can also mean the query failed, so only prune once the window list confirms the window is gone
    static func isConfirmedMissing(_ id: CGWindowID) -> Bool {
        let hasSpaceMembership = !SkyLightToolBelt.copySpaces(forWindows: [id]).isEmpty
        let descriptions = hasSpaceMembership ? nil : CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        let windowExists = descriptions.map { !$0.isEmpty }
        return shouldPrune(hasSpaceMembership: hasSpaceMembership, windowExists: windowExists)
    }

    nonisolated static func shouldPrune(hasSpaceMembership: Bool, windowExists: Bool?) -> Bool {
        !hasSpaceMembership && windowExists == false
    }

    static func persistedActions(stashed: [CGWindowID: StashedWindowInfo], pending: [CGWindowID: WindowAction]) -> [CGWindowID: WindowAction] {
        var actions = pending
        actions.merge(stashed.mapValues { $0.action.withID($0.action.stashID) }) { _, current in current }
        return actions
    }

    private func getStashedWindow(for windowId: CGWindowID, in windows: [Window], action: WindowAction) async -> StashedWindowInfo? {
        guard let window = windows.first(where: { $0.cgWindowID == windowId }) else { return nil }
        guard let screen = ScreenUtility.screenContaining(window) ?? NSScreen.main else { return nil }
        guard let peekSize = delegate?.stashedWindowVisiblePadding else { return nil }

        return await StashedWindowInfo.create(
            window: window,
            screen: screen,
            action: action,
            peekSize: peekSize
        )
    }
}
