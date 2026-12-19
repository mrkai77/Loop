//
//  ActionPickerView.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-22.
//

import Defaults
import Luminare
import SwiftUI

/// Picks an action, or a link to another binding that holds one.
struct ActionPickerView: View {
    enum Item: Hashable, Identifiable {
        case direction(WindowDirection)
        case binding(BindingIdentity)

        var id: Self { self }
    }

    private enum Context {
        /// Bindings may link to another kind, never their own.
        case binding(BindingIdentity)
        /// A cycle already repeats its steps and cannot contain another cycle.
        case cycleStep
        /// Each app stores its own fixed frame, so placement cannot follow a binding link.
        case initialPlacement
    }

    @BindingLinks private var resolver
    @Default(.enableRadialMenuCustomization) private var enableRadialMenuCustomization

    @State private var searchText = ""
    @State private var searchResults: [Item] = []
    @FocusState private var isSearchFocused: Bool

    @Binding private var selection: Item
    private let context: Context

    init(selection: Binding<Item>, owner: BindingIdentity?) {
        self._selection = selection
        self.context = owner.map(Context.binding) ?? .cycleStep
    }

    init(placement: Binding<WindowDirection>) {
        self._selection = Binding(
            get: { .direction(placement.wrappedValue) },
            set: { item in
                if case let .direction(direction) = item {
                    placement.wrappedValue = direction
                }
            }
        )
        self.context = .initialPlacement
    }

    private var directionSections: [PickerSection<Item>] {
        PickerSection.windowDirections.compactMap { section in
            let items = switch context {
            case .binding: section.items
            case .cycleStep: section.items.filter { !WindowAction($0).allowsRapidRepeat }
            case .initialPlacement: section.items.filter(InitialWindowFrames.supports)
            }
            return items.isEmpty ? nil : PickerSection(section.title, items.map(Item.direction))
        }
    }

    private var moreSection: PickerSection<Item> {
        var items: [Item] = [.direction(.custom)]
        if case .binding = context {
            items.append(.direction(.cycle))
        }
        return PickerSection(
            String(localized: "More", comment: "Section header in the action picker of the Keybinds tab"),
            items
        )
    }

    private var linkSections: [PickerSection<Item>] {
        if case .initialPlacement = context { return [] }
        let resolver = resolver

        func section(_ title: String, _ bindings: [BindingIdentity]) -> PickerSection<Item>? {
            let items = bindings
                .filter { binding in
                    if case let .binding(owner) = context {
                        return binding.kind != owner.kind && resolver.canBeLinked(binding)
                    }
                    return resolver.canBeLinked(fromCycle: binding)
                }
                .map(Item.binding)
            return items.isEmpty ? nil : PickerSection(title, items)
        }

        return [
            section(
                String(localized: "Your Keybinds", comment: "Section header in the action picker, listing the user’s keybinds to link to"),
                resolver.keybinds.map(\.identity)
            ),
            section(
                String(localized: "Your Gestures", comment: "Section header in the action picker, listing the user’s gestures to link to"),
                resolver.gestures.map(\.identity)
            ),
            section(
                String(localized: "Your Radial Menu", comment: "Section header in the action picker, listing the user’s radial menu actions to link to"),
                // The built-in radial menu isn't saved, so edits through a link to it would be lost
                enableRadialMenuCustomization ? resolver.radialMenuActions.map(\.identity) : []
            )
        ].compactMap(\.self)
    }

    var body: some View {
        let resolver = resolver
        let linkSections = linkSections
        let duplicates = duplicateBindings(in: linkSections, with: resolver)

        return VStack(spacing: 0) {
            TextField(
                String(localized: "Search for a window action", defaultValue: "Search"),
                text: $searchText
            )
            .textFieldStyle(.plain)
            .focused($isSearchFocused)
            .padding(12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    PickerList(
                        selection: $selection,
                        searchResults: $searchResults,
                        proxy: proxy,
                        sections: directionSections + [moreSection] + linkSections
                    ) { item in
                        HStack(spacing: 8) {
                            switch item {
                            case let .direction(direction):
                                IconView(direction: direction)
                                Text(direction.name)
                            case let .binding(identity):
                                if let action = resolver.target(of: identity)?.resolvedAction(with: resolver) {
                                    IconView(action: action)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(action.getName())

                                        if duplicates.contains(identity), let subtitle = bindingSubtitle(for: identity, in: resolver) {
                                            Text(subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .lineLimit(1)
                                }

                                Spacer()

                                BindingLinkToolTip(kind: identity.kind)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                    .padding(8)
                    .luminareCornerRadius(12)
                }
            }
        }
        .onAppear {
            searchText = ""
            computeSearchResults()
            Task { @MainActor in
                isSearchFocused = true
            }
        }
        .onDisappear {
            searchText = ""
        }
        .onChange(of: searchText) { _ in
            computeSearchResults()
        }
    }

    private func duplicateBindings(in sections: [PickerSection<Item>], with resolver: BindingLinkResolver) -> Set<BindingIdentity> {
        Set(sections.flatMap { section in
            let bindings: [(identity: BindingIdentity, name: String)] = section.items.compactMap { item in
                guard case let .binding(identity) = item,
                      let action = resolver.target(of: identity)?.resolvedAction(with: resolver)
                else { return nil }
                return (identity, action.getName().lowercased())
            }
            return Dictionary(grouping: bindings, by: \.name).values
                .filter { $0.count > 1 }
                .flatMap { $0.map(\.identity) }
        })
    }

    /// Tells apart radial menu actions that share a name by their slot.
    private func bindingSubtitle(for identity: BindingIdentity, in resolver: BindingLinkResolver) -> String? {
        guard identity.kind == .radialMenu else { return nil }
        let slots = resolver.radialMenuActions
        guard let index = slots.firstIndex(where: { $0.id == identity.id }) else { return nil }
        if index == slots.count - 1 { return WindowDirection.center.name }
        return String(localized: "Slot \(index + 1)", comment: "Numbered radial menu slot in the action picker, starting at 1")
    }

    private func computeSearchResults() {
        guard !searchText.isEmpty else {
            searchResults = []
            return
        }

        let key = searchText.lowercased()
        let resolver = resolver

        // More stays at the end, whatever the search
        let matches = (directionSections + linkSections)
            .flatMap(\.items)
            .compactMap { item -> (Item, Int)? in
                let score: Int?
                switch item {
                case let .direction(direction):
                    score = Self.fuzzyScore(direction.name, key)
                case let .binding(identity):
                    let name = resolver.target(of: identity)?.resolvedAction(with: resolver)?.getName()
                    let subtitle = bindingSubtitle(for: identity, in: resolver)
                    let names = [name, subtitle].compactMap(\.self)
                    score = names.compactMap { Self.fuzzyScore($0, key) }.min()
                }

                return score.map { (item, $0) }
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)

        searchResults = matches + moreSection.items
    }

    /// Scores how well a search pattern matches an action name. Lower scores rank higher.
    /// - Parameters:
    ///   - text: The action name to match against.
    ///   - pattern: The search text entered by the user.
    /// - Returns: `0` for a prefix match, `1` for a substring match, `2` if the pattern's
    ///   characters appear in order within the text, or `nil` if there is no match.
    static func fuzzyScore(_ text: String, _ pattern: String) -> Int? {
        let text = text.lowercased()
        let pattern = pattern.lowercased()

        // Strong prefix match
        if text.hasPrefix(pattern) { return 0 }

        // Contains substring
        if text.contains(pattern) { return 1 }

        // Subsequence fuzzy match (letters appear in order)
        var tIndex = text.startIndex
        var pIndex = pattern.startIndex
        while tIndex < text.endIndex, pIndex < pattern.endIndex {
            if text[tIndex] == pattern[pIndex] {
                pIndex = pattern.index(after: pIndex)
            }
            tIndex = text.index(after: tIndex)
        }

        if pIndex == pattern.endIndex { return 2 }

        return nil
    }
}

/// What kind of binding picking it links to
private struct BindingLinkToolTip: View {
    let kind: LoopBindingKind

    var body: some View {
        LuminareToolTip(image: image, text: text)
    }

    private var text: String {
        switch kind {
        case .keybind:
            String(localized: "Links to this keybind. Changes apply to both.", comment: "A tooltip on a keybind in the action picker, explaining that picking it links to the keybind, so changes to either change both")
        case .gesture:
            String(localized: "Links to this gesture. Changes apply to both.", comment: "A tooltip on a gesture in the action picker, explaining that picking it links to the gesture, so changes to either change both")
        case .radialMenu:
            String(localized: "Links to this radial menu action. Changes apply to both.", comment: "A tooltip on a radial menu action in the action picker, explaining that picking it links to the radial menu action, so changes to either change both")
        }
    }

    private var image: Image {
        switch kind {
        case .keybind: Image(systemName: "keyboard.fill")
        case .gesture: Image(systemName: "hand.draw.fill")
        case .radialMenu: Image(.loop)
        }
    }
}
