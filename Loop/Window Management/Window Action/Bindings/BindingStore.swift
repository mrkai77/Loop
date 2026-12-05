//
//  BindingStore.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-23.
//

import Defaults
import Foundation

/// Saves bindings to settings, including edits through links and the config IDs links find them by
@MainActor
enum BindingStore {
    private enum Change {
        case target(BindingTarget)
        case configID(String)
    }

    // MARK: - Editing

    /// Saves an action edited through `link` to the binding it links to
    @discardableResult
    static func save(_ action: WindowAction, through link: BindingLink) -> Bool {
        let resolver = BindingLinkResolver.current
        guard let linked = resolver.identity(of: link), resolver.target(of: linked)?.action != nil else {
            return false
        }

        return update(linked, .target(.action(action)))
    }

    static func saveEdited(_ action: WindowAction, for owner: BindingIdentity) {
        let resolver = BindingLinkResolver.current
        guard let target = resolver.target(of: owner),
              let current = target.editableAction(with: resolver),
              action.id == current.id, action.direction == current.direction
        else { return }

        if let link = target.link {
            save(action, through: link)
        } else {
            update(owner, .target(.action(action)))
        }
    }

    static func link(to identity: BindingIdentity) -> BindingLink {
        BindingLink(identity.kind, id: configID(for: identity))
    }

    /// Points the links to `identity` at what it now links to, as links don't chain
    static func relink(linksTo identity: BindingIdentity, to link: BindingLink) {
        let resolver = BindingLinkResolver.current
        rewriteTargets { $0.relinking(identity, to: link, from: $1, with: resolver) }
    }

    /// Cycle steps can't link to a cycle or a repeating action, so steps linking to `identity` keep what it ran
    static func detachCycleSteps(linkingTo identity: BindingIdentity, before action: WindowAction) {
        guard !BindingLinkResolver.canUseAsCycleStep(action) else {
            return
        }

        let resolver = BindingLinkResolver.current
        rewriteTargets { target, _ in target.detachingCycleSteps(linkingTo: identity, with: resolver) }
    }

    /// Keeps what the linked bindings ran before the source stops holding an action
    static func unlinkBindings(linkingTo identity: BindingIdentity) {
        let resolver = BindingLinkResolver.current
        rewriteTargets { target, _ in target.removingLinks(to: [identity], .unlink, with: resolver) }
    }

    /// Keeps the previous actions of links that can't run a replacement
    static func unlinkBeforeReplacing<Binding: ActionBinding>(with replacements: [Binding]) {
        let resolver = BindingLinkResolver.current
        rewriteTargets { target, owner in
            guard owner.kind != Binding.bindingKind else { return nil }
            return target.removingLinks(.unlink, with: resolver) { link, isCycleStep in
                guard link.kind == Binding.bindingKind, resolver.editableAction(for: link) != nil else { return false }
                guard let replacement = replacements.first(where: { $0.isLinked(by: link) })?.bindingTarget?.action else { return true }
                return isCycleStep && !BindingLinkResolver.canUseAsCycleStep(replacement)
            }
        }
    }

    /// Removes the bindings, with links to them handled as `links` says, so none are left leading nowhere
    static func remove(_ identities: Set<BindingIdentity>, linksToThem links: LinksToRemovedBindings) {
        let resolver = BindingLinkResolver.current
        remove(.keybinds, identities, linksToThem: links, with: resolver)
        remove(.gestures, identities, linksToThem: links, with: resolver)
        remove(.radialMenuActions, identities, linksToThem: links, with: resolver)
    }

    // MARK: - Config IDs

    /// The binding's config ID, saving the id the CLI shows the first time a link or the CLI refers to it.
    /// Skips ids that links to a removed binding still refer to, so those links don't start running this one
    @discardableResult
    static func configID(for identity: BindingIdentity) -> String {
        let resolver = BindingLinkResolver.current
        if let configID = resolver.configID(of: identity) {
            return configID
        }

        // A removed binding keeps its UUID, so a link to it still reads as removed
        guard let configID = newConfigID(for: identity, in: resolver) else {
            return identity.id.uuidString
        }

        keep(configID, for: identity)
        return configID
    }

    /// The id the CLI shows for the binding, moved past ids that links or its other bindings already use.
    /// `nil` once it's removed
    static func newConfigID(for identity: BindingIdentity, in resolver: BindingLinkResolver) -> String? {
        var ids = LoopAutomationIdentity.cliIDs(of: identity.kind, in: resolver)
        guard let derived = ids.removeValue(forKey: identity.id) else {
            return nil
        }

        return LoopAutomationIdentity.nextFreeID(derived, taken: resolver.linkedIDs(of: identity.kind).union(ids.values))
    }

    /// Saves the ID unless the binding already has one or a dangling link reserves it
    static func keep(_ id: String, for identity: BindingIdentity) {
        let resolver = BindingLinkResolver.current
        guard resolver.configID(of: identity) == nil,
              resolver.target(of: identity) != nil,
              !resolver.linkedIDs(of: identity.kind).contains(id)
        else { return }

        update(identity, .configID(id))
    }

    // MARK: - Saving

    /// Only changes bindings in settings, so not the built-in radial menu
    @discardableResult
    private static func update(_ identity: BindingIdentity, _ change: Change) -> Bool {
        switch identity.kind {
        case .keybind: update(.keybinds, id: identity.id, change)
        case .gesture: update(.gestures, id: identity.id, change)
        case .radialMenu: update(.radialMenuActions, id: identity.id, change)
        }
    }

    private static func rewriteTargets(_ transform: (BindingTarget, BindingIdentity) -> BindingTarget?) {
        rewriteTargets(.keybinds, transform)
        rewriteTargets(.gestures, transform)
        rewriteTargets(.radialMenuActions, transform)
    }

    private static func rewriteTargets(
        _ key: Defaults.Key<[some ActionBinding & Defaults.Serializable]>,
        _ transform: (BindingTarget, BindingIdentity) -> BindingTarget?
    ) {
        var bindings = Defaults[key]
        for index in bindings.indices {
            let owner = bindings[index].identity
            if let target = bindings[index].bindingTarget.flatMap({ transform($0, owner) }) {
                _ = bindings[index].setTarget(target)
            }
        }

        if bindings != Defaults[key] {
            Defaults[key] = bindings
        }
    }

    private static func remove(
        _ key: Defaults.Key<[some ActionBinding & Defaults.Serializable]>,
        _ identities: Set<BindingIdentity>,
        linksToThem links: LinksToRemovedBindings,
        with resolver: BindingLinkResolver
    ) {
        var bindings = Defaults[key]
        bindings.removeAll { identities.contains($0.identity) }
        for index in bindings.indices.reversed() {
            guard let target = bindings[index].bindingTarget else {
                continue
            }

            if let kept = target.removingLinks(to: identities, links, with: resolver) {
                _ = bindings[index].setTarget(kept)
            } else {
                bindings.remove(at: index)
            }
        }

        if bindings != Defaults[key] {
            Defaults[key] = bindings
        }
    }

    private static func update(
        _ key: Defaults.Key<[some ActionBinding & Defaults.Serializable]>,
        id: UUID,
        _ change: Change
    ) -> Bool {
        guard let index = Defaults[key].firstIndex(where: { $0.id == id }) else {
            return false
        }

        switch change {
        case let .target(target):
            return Defaults[key][index].setTarget(target)
        case let .configID(configID):
            Defaults[key][index].configID = configID
            return true
        }
    }
}

// MARK: - Targets

@MainActor
extension BindingTarget {
    /// Edits through a link change the linked binding. When the link leads nowhere, the edit becomes its own action
    mutating func saveEdited(_ action: WindowAction) {
        if let link, BindingStore.save(action, through: link) {
            return
        }

        self = .action(action)
    }

    /// A link that leads nowhere shows as no action
    func pickerItem(with resolver: BindingLinkResolver) -> ActionPickerView.Item {
        switch self {
        case let .action(action): .direction(action.direction)
        case let .link(link): resolver.identity(of: link).map(ActionPickerView.Item.binding) ?? .direction(.noAction)
        }
    }

    /// Picking an action through a link changes the linked binding. Links to `owner` follow it to its new link.
    /// Returns the picked direction, so the row can open its editor
    mutating func pick(_ item: ActionPickerView.Item, owner: BindingIdentity?) -> WindowDirection? {
        switch item {
        case let .binding(identity):
            let link = BindingStore.link(to: identity)
            if let owner {
                BindingStore.relink(linksTo: owner, to: link)
            }
            self = .link(link)
            return nil
        case let .direction(direction):
            let resolver = BindingLinkResolver.current
            if let link, let linkedIdentity = resolver.identity(of: link), var linked = resolver.editableAction(for: link) {
                linked.pick(direction)
                BindingStore.detachCycleSteps(linkingTo: linkedIdentity, before: linked)
                BindingStore.save(linked, through: link)
                return direction
            }

            var action = action ?? WindowAction(.noAction)
            action.pick(direction)
            if let owner {
                BindingStore.detachCycleSteps(linkingTo: owner, before: action)
            }
            self = .action(action)
            return direction
        }
    }
}
