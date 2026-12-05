//
//  CycleActionCoordinator.swift
//  Loop
//
//  Created by Kai Azim on 2026-08-30.
//

import CoreGraphics

struct CycleActionCoordinator {
    enum SelectionMode {
        case advance(CycleProgressStore.Direction)
        case selectCurrent
        /// Like `selectCurrent`, but coming from outside the cycle resumes this session's progress.
        /// Used by gestures, where moving back into an already visited action shouldn't move on in its cycle.
        case resumeCurrent
    }

    struct Proposal {
        let action: WindowAction

        fileprivate let selection: CycleProgressStore.Selection
    }

    /// The keys of the keybind that runs an action, which actions don't carry
    typealias KeyLookup = (WindowAction) -> Set<CGKeyCode>

    private var progressStore = CycleProgressStore()
    private var keybindSequenceOriginAction: WindowAction?
    private let keys: KeyLookup

    init(keys: @escaping KeyLookup) {
        self.keys = keys
    }

    mutating func proposeAction(
        for targetWindowID: CGWindowID,
        in cycleAction: WindowAction,
        currentAction: WindowAction,
        currentParentAction: WindowAction?,
        recordedAction: WindowAction?,
        restartAtBeginningWhenInterrupted: Bool,
        mode: SelectionMode
    ) -> Proposal? {
        let currentActionBelongsToCycle = Self.belongs(currentAction, from: currentParentAction, to: cycleAction)
        let isInsideCycle = currentActionBelongsToCycle || Self.isRepeatingLongerKeybind(
            currentAction: currentAction,
            currentParentAction: currentParentAction,
            keybindSequenceOriginAction: keybindSequenceOriginAction,
            in: cycleAction,
            keys: keys
        )
        let restartAtBeginning = Self.shouldRestartAtBeginning(
            whenEnabled: restartAtBeginningWhenInterrupted,
            currentAction: currentAction,
            currentParentAction: currentParentAction,
            keybindSequenceOriginAction: keybindSequenceOriginAction,
            in: cycleAction,
            keys: keys
        )

        // Inside the cycle, progress continues from this session. Entering it starts from the window's recorded
        // progress, except for gestures moving back into an action they already visited.
        let origin: CycleProgressStore.Origin = if isInsideCycle {
            .sessionProgress(fallback: currentActionBelongsToCycle ? currentAction : nil)
        } else if case .resumeCurrent = mode {
            .sessionProgress(fallback: nil)
        } else {
            .action(restartAtBeginning ? nil : recordedAction)
        }

        // Selecting a cycle from outside shows what advancing into it would select
        let direction: CycleProgressStore.Direction? = switch mode {
        case let .advance(direction): direction
        case .selectCurrent: isInsideCycle ? nil : .forward
        case .resumeCurrent: nil
        }

        let selection = progressStore.proposeSelection(
            for: targetWindowID,
            in: cycleAction,
            from: origin,
            moving: direction
        )

        guard let selection else {
            return nil
        }

        return Proposal(action: selection.action, selection: selection)
    }

    mutating func commit(
        _ proposal: Proposal,
        for targetWindowID: CGWindowID,
        in cycleAction: WindowAction
    ) -> WindowAction? {
        progressStore.commit(
            proposal.selection,
            for: targetWindowID,
            in: cycleAction
        )
    }

    mutating func recordActionTransition(
        from currentAction: WindowAction,
        currentParentAction: WindowAction?,
        to newAction: WindowAction,
        newParentAction: WindowAction?
    ) {
        let currentBindingAction = currentParentAction ?? currentAction
        let nextBindingAction = newParentAction ?? newAction
        let currentKeys = keys(currentBindingAction)
        let continuesKeybindSequence = !currentKeys.isEmpty
            && currentKeys.isStrictSubset(of: keys(nextBindingAction))

        if !continuesKeybindSequence {
            keybindSequenceOriginAction = currentBindingAction
        }
    }

    static func shouldRestartAtBeginning(
        whenEnabled isEnabled: Bool,
        currentAction: WindowAction,
        currentParentAction: WindowAction?,
        keybindSequenceOriginAction: WindowAction?,
        in cycleAction: WindowAction,
        keys: KeyLookup
    ) -> Bool {
        let isRepeatingLongerKeybind = isRepeatingLongerKeybind(
            currentAction: currentAction,
            currentParentAction: currentParentAction,
            keybindSequenceOriginAction: keybindSequenceOriginAction,
            in: cycleAction,
            keys: keys
        )

        return isEnabled && (
            !isRepeatingLongerKeybind && (
                currentAction.direction == .noSelection ||
                    !belongs(currentAction, from: currentParentAction, to: cycleAction)
            )
        )
    }

    /// Cycles linking to one stash share its id, so an action only belongs to the cycle it was run from
    private static func belongs(_ action: WindowAction, from parentAction: WindowAction?, to cycleAction: WindowAction) -> Bool {
        parentAction?.id == cycleAction.id && cycleAction.cycleActions?.contains { $0.id == action.id } == true
    }

    /// Holding a shorter keybind while repeating the cycle's longer one briefly selects the shorter action first
    private static func isRepeatingLongerKeybind(
        currentAction: WindowAction,
        currentParentAction: WindowAction?,
        keybindSequenceOriginAction: WindowAction?,
        in cycleAction: WindowAction,
        keys: KeyLookup
    ) -> Bool {
        let currentKeys = keys(currentParentAction ?? currentAction)
        return keybindSequenceOriginAction?.id == cycleAction.id
            && !currentKeys.isEmpty
            && currentKeys.isStrictSubset(of: keys(cycleAction))
    }
}
