//
//  KeybindResolver.swift
//  Loop
//
//  Created by Kai Azim on 2026-08-28.
//

import CoreGraphics

/// Matches keyboard events without mutating `KeybindTrigger` state
enum KeybindResolver {
    enum EventType {
        case keyDown
        case keyUp
        case flagsChanged
        case modifierUp
    }

    struct TriggerConfiguration {
        let keys: Set<CGKeyCode>
        let isSideDependent: Bool

        var normalizedKeys: Set<CGKeyCode> {
            isSideDependent ? keys : keys.baseModifiers
        }

        func pressedKeys(_ keys: Set<CGKeyCode>, modifiers: Set<CGKeyCode>) -> Set<CGKeyCode> {
            keys.union(isSideDependent ? modifiers : modifiers.baseModifiers)
        }

        /// The action keys must still be present after removing the trigger
        func canMatch(_ actionKeys: Set<CGKeyCode>) -> Bool {
            guard actionKeys == actionKeys.baseModifiers else { return false }
            if !isSideDependent { return actionKeys.isDisjoint(with: normalizedKeys) }

            let pairs: [CGKeyCode: CGKeyCode] = [
                .kVK_Shift: .kVK_RightShift, .kVK_Control: .kVK_RightControl,
                .kVK_Option: .kVK_RightOption, .kVK_Command: .kVK_RightCommand
            ]
            return !actionKeys.contains { key in
                keys.contains(key) && (pairs[key].map(keys.contains) ?? true)
            }
        }
    }

    struct Input {
        let eventType: EventType
        let isRepeat: Bool
        let pressedKeys: Set<CGKeyCode>
        let modifierKeys: Set<CGKeyCode>
        let trigger: TriggerConfiguration
        let isLoopOpen: Bool
        var isOpeningFromKeybind = false
        let actionsByKeybind: [Set<CGKeyCode>: WindowAction]
        let bypassedActionsByKeybind: [Set<CGKeyCode>: WindowAction]
    }

    enum Effect: Equatable {
        case none
        case open(
            action: WindowAction,
            overrideExistingTriggerDelayAction: Bool
        )
        case close(force: Bool)
    }

    enum Handling: Equatable {
        case forward
        case consume
        case opening
        /// Consumed once Loop is open. Until a trigger delay or double-click opens it, the key is typed as usual
        case consumeIfLoopOpens
    }

    struct Decision {
        let effect: Effect
        let handling: Handling
        var isBypassedKeybind = false
        var notifyDoubleClickKeyUp = false
    }

    /// Resolves an event using eager, exact key matching.
    ///
    /// Key-up events never match actions, so releasing a chord cannot trigger its subset.
    static func resolve(_ input: Input) -> Decision {
        let allPressedKeys = input.trigger.pressedKeys(input.pressedKeys, modifiers: input.modifierKeys)
        let triggerKeys = input.trigger.normalizedKeys
        let containsTrigger = allPressedKeys.isSuperset(of: triggerKeys)
        let actionKeys = allPressedKeys.subtracting(triggerKeys).baseModifiers
        let allPressedKeysBaseModifiers = allPressedKeys.baseModifiers

        if input.isLoopOpen || input.isOpeningFromKeybind, input.pressedKeys.contains(.kVK_Escape) {
            return .init(
                effect: .close(force: true),
                handling: .consume
            )
        }

        let releasedLastKey = !input.isLoopOpen && !input.isOpeningFromKeybind && allPressedKeys.isEmpty

        guard input.eventType != .keyUp else {
            return .init(effect: .none, handling: .forward, notifyDoubleClickKeyUp: releasedLastKey)
        }

        if input.isLoopOpen, input.eventType != .keyDown, !containsTrigger {
            return .init(effect: .close(force: false), handling: .forward)
        }

        if input.eventType != .modifierUp, containsTrigger, let action = input.actionsByKeybind[actionKeys] {
            return actionDecision(
                action,
                isRepeat: input.isRepeat
            )
        }

        if input.eventType != .modifierUp, let action = input.bypassedActionsByKeybind[allPressedKeysBaseModifiers] {
            return actionDecision(
                action,
                isRepeat: input.isRepeat,
                isBypassedKeybind: true
            )
        }

        if containsTrigger {
            if input.eventType != .modifierUp, allPressedKeys == triggerKeys {
                return .init(
                    effect: .open(
                        action: .init(.noSelection),
                        overrideExistingTriggerDelayAction: !input.isRepeat
                    ),
                    handling: .opening
                )
            }
        } else {
            return .init(
                effect: .close(force: false),
                handling: .forward,
                notifyDoubleClickKeyUp: input.eventType == .modifierUp && releasedLastKey
            )
        }

        return .init(effect: .none, handling: .forward)
    }

    private static func actionDecision(
        _ action: WindowAction,
        isRepeat: Bool,
        isBypassedKeybind: Bool = false
    ) -> Decision {
        let shouldActivate = !isRepeat || (
            action.direction != .cycle && action.allowsRapidRepeat
        )

        return .init(
            effect: shouldActivate
                ? .open(action: action, overrideExistingTriggerDelayAction: true)
                : .none,
            handling: .consumeIfLoopOpens,
            isBypassedKeybind: isBypassedKeybind
        )
    }
}
