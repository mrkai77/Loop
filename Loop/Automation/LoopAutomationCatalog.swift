//
//  LoopAutomationCatalog.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-22.
//

import CoreGraphics
import Defaults
import Foundation

/// Everything the CLI and URLs can list and run, with the ids they're addressed by
@MainActor
struct LoopAutomationCatalog {
    /// A keybind, gesture or radial menu action, and the action it runs
    struct Binding {
        /// Which binding it is, so the CLI can save the id it was called by
        let identity: BindingIdentity
        /// `nil` when it can't be run, like a gesture that opens the radial menu
        let id: String?
        /// `nil` when it doesn't run an action, like a gesture that opens the radial menu
        let action: WindowAction?
        let linkedTarget: LoopTarget?
        let trigger: String?
        let isActive: Bool
        let note: String?

        var target: LoopTarget? {
            id.map { .binding(identity.kind, id: $0) }
        }

        var summary: LoopBindingSummary {
            LoopBindingSummary(
                kind: identity.kind,
                id: id,
                target: target?.description,
                action: action.map(LoopAutomationCatalog.boundAction),
                linkedTarget: linkedTarget?.description,
                trigger: trigger,
                isActive: isActive,
                note: note
            )
        }
    }

    private let resolver: BindingLinkResolver
    private let conflictingKeybindIDs: Set<UUID>
    private let ids: [LoopBindingKind: [UUID: String]]

    init(resolver: BindingLinkResolver = .current, triggerKey: Set<CGKeyCode> = Defaults[.triggerKey]) {
        self.resolver = resolver
        self.conflictingKeybindIDs = Keybind.conflictingIDs(in: resolver.keybinds, triggerKey: triggerKey)
        self.ids = Dictionary(uniqueKeysWithValues: LoopBindingKind.allCases.map { ($0, LoopAutomationIdentity.cliIDs(of: $0, in: resolver)) })
    }

    // MARK: - Built-in Actions

    /// The Keybinds tab's action picker with every desktop, minus actions that have to be configured first
    static func builtInActions() -> [(direction: WindowDirection, category: String)] {
        PickerSection.windowDirections(allDesktops: true).flatMap { section in
            section.items
                .filter(\.isRunnableOnItsOwn)
                .map { ($0, section.title) }
        }
    }

    /// Accepts the listed key, the older spellings URLs used, and any case: `left-half`, `lefthalf` or `LeftHalf`
    static func builtInAction(named name: String) -> WindowDirection? {
        WindowDirection.matching(name).flatMap { $0.isRunnableOnItsOwn ? $0 : nil }
    }

    nonisolated static func boundAction(_ action: WindowAction) -> LoopBoundAction {
        LoopBoundAction(key: action.direction.automationKey, name: action.getName())
    }

    // MARK: - Bindings

    var keybindRows: [Binding] {
        resolver.keybinds.map { keybind in
            let hasConflict = conflictingKeybindIDs.contains(keybind.id)
            let note: String? = if let missingLink = missingLinkNote(keybind.target.link) {
                missingLink
            } else if !keybind.isAssigned {
                "No keys"
            } else if hasConflict {
                "Conflicts with another keybind"
            } else {
                nil
            }

            return Binding(
                identity: keybind.identity,
                id: id(of: keybind.identity),
                action: keybind.resolvedAction(with: resolver),
                linkedTarget: linkedTarget(keybind.target.link),
                trigger: keybind.isAssigned ? Self.keybindDescription(keybind) : nil,
                isActive: keybind.isAssigned && !hasConflict,
                note: note
            )
        }
    }

    /// Legacy URLs match the name saved on the keybind itself
    func legacyKeybind(named name: String, scope: AutomationRequest.LegacyNameScope) -> Binding? {
        let name = name.lowercased()
        let index = resolver.keybinds.firstIndex { keybind in
            guard let action = keybind.target.action, action.name?.lowercased() == name else { return false }
            return scope == .keybinds || action.direction.isCustomizable
        }
        return index.map { keybindRows[$0] }
    }

    var radialMenuRows: [Binding] {
        let actions = resolver.radialMenuActions
        return actions.indices.map { index in
            let action = actions[index]
            let isCenter = index == actions.count - 1
            return Binding(
                identity: action.identity,
                id: id(of: action.identity),
                action: action.resolvedAction(with: resolver),
                linkedTarget: linkedTarget(action.target.link),
                trigger: isCenter ? "Center" : "Slot \(index + 1)",
                isActive: true,
                note: missingLinkNote(action.target.link)
            )
        }
    }

    var gestureRows: [Binding] {
        let activeIDs = Set(GestureBinding.activeGestures(in: resolver.gestures).map(\.id))

        return resolver.gestures.map { gesture in
            let isActive = activeIDs.contains(gesture.id)
            let note: String? = if gesture.bindingTarget == nil {
                "Can’t be run"
            } else if let missingLink = missingLinkNote(gesture.bindingTarget?.link) {
                missingLink
            } else if !gesture.isAssigned {
                "No gesture"
            } else if !isActive {
                "Conflicts with another gesture"
            } else {
                nil
            }

            return Binding(
                identity: gesture.identity,
                id: id(of: gesture.identity),
                action: gesture.resolvedAction(with: resolver),
                linkedTarget: linkedTarget(gesture.bindingTarget?.link),
                trigger: Self.gestureDescription(gesture),
                isActive: isActive,
                note: note
            )
        }
    }

    func bindings(of kind: LoopBindingKind) -> [Binding] {
        switch kind {
        case .keybind: keybindRows
        case .gesture: gestureRows
        case .radialMenu: radialMenuRows
        }
    }

    func binding(of kind: LoopBindingKind, id: String) -> Binding? {
        let id = id.lowercased()
        return bindings(of: kind).first { $0.id?.lowercased() == id }
    }

    // MARK: - Ids

    private func id(of identity: BindingIdentity) -> String? {
        ids[identity.kind]?[identity.id]
    }

    /// Links are kept after what they link to is removed, and then run nothing
    private func missingLinkNote(_ link: BindingLink?) -> String? {
        guard let link, resolver.resolvedAction(for: link) == nil else {
            return nil
        }

        if let identity = resolver.identity(of: link) {
            return resolver.target(of: identity) != nil
                ? "Links to something that doesn’t run an action"
                : "Links to a gesture that opens the radial menu"
        }

        return switch link.kind {
        case .keybind: "Links to a keybind that was removed"
        case .gesture: "Links to a gesture that was removed"
        case .radialMenu: "Links to a radial menu action that was removed"
        }
    }

    private func linkedTarget(_ link: BindingLink?) -> LoopTarget? {
        guard let link, let identity = resolver.identity(of: link) else { return nil }
        if identity.kind == .radialMenu {
            guard let slot = activeRadialMenuSlot(for: identity) else { return nil }
            return id(of: slot.identity).map { .binding(.radialMenu, id: $0) }
        }

        return id(of: identity).map { .binding(identity.kind, id: $0) }
    }

    private func activeRadialMenuSlot(for identity: BindingIdentity) -> RadialMenuBinding? {
        guard let saved = resolver.savedRadialMenuActions.first(where: { $0.id == identity.id }) else { return nil }
        if let active = resolver.radialMenuActions.first(where: { $0 == saved }) { return active }

        // With customization off, an unchanged default slot may have a different runtime UUID.
        guard let configID = saved.configID, let action = saved.target.action,
              let active = resolver.radialMenuActions.first(where: { $0.configID == configID }),
              active.target.action?.semanticKey == action.semanticKey
        else { return nil }
        return active
    }

    // MARK: - Triggers

    private static func gestureDescription(_ gesture: GestureBinding) -> String? {
        guard let name = gesture.displayName else {
            return nil
        }

        return "\(name), \(gesture.effectiveActivationZone.displayName)"
    }

    /// Modifiers first, in the order macOS menus use, such as "Trigger + ⌃⇧A"
    private static func keybindDescription(_ keybind: Keybind) -> String {
        let keys = keybind.keys
        let modifierOrder: [(CGKeyCode, String)] = [
            (.kVK_Function, "fn"),
            (.kVK_Control, "⌃"),
            (.kVK_Option, "⌥"),
            (.kVK_Shift, "⇧"),
            (.kVK_Command, "⌘")
        ]

        let baseModifiers = Set(keys.filter(\.isModifier).map(\.baseModifier))
        let modifiers = modifierOrder
            .filter { baseModifiers.contains($0.0) }
            .map(\.1)
            .joined()

        let others = keys
            .filter { !$0.isModifier }
            .sorted()
            .map(keyName)
            .joined(separator: " ")

        let combination = modifiers + others
        return keybind.bypassTriggerKey ? combination : "Trigger + \(combination)"
    }

    /// The same names and symbols the Keybinds tab shows, such as "↩" and "␣"
    private static func keyName(_ key: CGKeyCode) -> String {
        guard let name = key.humanReadable?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return "Key \(key)"
        }

        return name.uppercased()
    }
}

// MARK: - Window Directions

extension WindowDirection {
    /// The kebab-case key the CLI and URLs use, which is also what Loop's settings file will use
    var automationKey: String {
        self == .noAction ? "none" : LoopAutomationIdentity.kebabCase(rawValue)
    }

    /// Ignores case and hyphens, so `left-half`, `lefthalf` and `LeftHalf` all match
    static func matching(_ name: String) -> WindowDirection? {
        let compact = name.lowercased().replacingOccurrences(of: "-", with: "")
        if compact == "noaction" {
            return .noAction
        }

        return allCases.first { $0.automationKey.replacingOccurrences(of: "-", with: "") == compact }
    }

    /// Built-in actions that do something without being configured first
    var isRunnableOnItsOwn: Bool {
        !isNoOp && !isCustomizable && self != .cycle
    }
}
