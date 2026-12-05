//
//  TriggerDelayTimer.swift
//  Loop
//
//  Created by Kai Azim on 2025-10-27.
//

import Defaults
import Foundation
import os

/// A utility class that delays triggering an action until a specified amount of time has passed.
///
/// It is used to defer the execution of a callback (in this case, opening Loop) by a user-configurable
/// number of seconds, as defined by the user’s `Defaults[.triggerDelay]` setting.
/// When using keybinds, you may also want to update the starting action without restarting the timer.
/// In that case, use the `updateStartingAction` method.
final class TriggerDelayTimer<Action> {
    private struct Pending {
        let id: UUID
        var action: Action
        let task: Task<(), Never>
    }

    private let pending = OSAllocatedUnfairLock<Pending?>(uncheckedState: nil)
    private let openCallback: (Action) -> ()

    /// Indicates whether the delay timer is currently active.
    var isActive: Bool { pending.withLockUnchecked { $0 != nil } }

    /// Creates a new `TriggerDelayTimer` instance with the specified callback to invoke after a user-configured delay has elapsed.
    /// - Parameter openCallback: A closure called once the trigger delay completes. It receives the latest starting action.
    init(openCallback: @escaping (Action) -> ()) {
        self.openCallback = openCallback
    }

    deinit {
        cancel()
    }

    /// Handles a trigger event (such as a key press) and starts or restarts the delay timer.
    ///
    /// If another trigger is received before the delay elapses, the previous timer is canceled and restarted.
    /// Once the delay passes without interruption, the callback receives the latest starting action.
    /// - Parameters:
    ///   - startingAction: The action associated with the trigger.
    ///   - delay: The time to wait before invoking the callback. Defaults to the user's trigger delay.
    func handleTrigger(startingAction action: Action, delay: Duration = .seconds(Defaults[.triggerDelay])) {
        let id = UUID()
        pending.withLockUnchecked { pending in
            pending?.task.cancel()
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                let action = self.pending.withLockUnchecked { pending -> Action? in
                    guard let current = pending, current.id == id else { return nil }
                    pending = nil
                    return current.action
                }
                if let action { openCallback(action) }
            }
            pending = Pending(id: id, action: action, task: task)
        }
    }

    /// Updates the stored `startingAction` value without restarting the timer. To be used with keybinds.
    /// - Parameter newAction: The new action to associate with the current trigger delay.
    func updateStartingAction(with newAction: Action) {
        pending.withLockUnchecked { $0?.action = newAction }
    }

    /// Cancels any active delay timer and clears the stored action.
    func cancel() {
        pending.withLockUnchecked {
            $0?.task.cancel()
            $0 = nil
        }
    }
}
