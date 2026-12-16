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
/// Bindings of `owner`'s kind are left out, as only cycle steps link to their own kind
struct ActionPickerView: View {
    enum Item: Hashable, Identifiable {
        case direction(WindowDirection)
        case binding(BindingIdentity)

        var id: Self { self }
    }

    @BindingLinks private var resolver
    @Default(.enableRadialMenuCustomization) private var enableRadialMenuCustomization

    @State private var searchText = ""
    @State private var searchResults: [Item] = []
    @FocusState private var isSearchFocused: Bool

    @Binding private var selection: Item
    /// `nil` for a cycle step
    private let owner: BindingIdentity?

    init(selection: Binding<Item>, owner: BindingIdentity?) {
        self._selection = selection
        self.owner = owner
    }

    private var isInCycle: Bool {
        owner == nil
    }

    private var directionSections: [PickerSection<Item>] {
        PickerSection.windowDirections.compactMap { section in
            // A cycle already repeats its steps
            let items = isInCycle ? section.items.filter { !WindowAction($0).allowsRapidRepeat } : section.items
            return items.isEmpty ? nil : PickerSection(section.title, items.map(Item.direction))
        }
    }

    private var moreSection: PickerSection<Item> {
        PickerSection(
            String(localized: "More", comment: "Section header in the action picker of the Keybinds tab"),
            isInCycle ? [Item.direction(.custom)] : [Item.direction(.custom), .direction(.cycle)]
        )
    }

    private var linkSections: [PickerSection<Item>] {
        let resolver = resolver

        func section(_ title: String, _ bindings: [BindingIdentity]) -> PickerSection<Item>? {
            let items = bindings
                .filter { $0.kind != owner?.kind }
                .filter { isInCycle ? resolver.canBeLinked(fromCycle: $0) : resolver.canBeLinked($0) }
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
                                            subtitle.text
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

    /// Tells apart bindings whose actions share a name, with the plain text search matches against.
    private func bindingSubtitle(for identity: BindingIdentity, in resolver: BindingLinkResolver) -> (text: Text, searchText: String)? {
        bindingSubtitleText(for: identity, in: resolver).map { (Text($0), $0) } ?? cycleSubtitle(for: identity, in: resolver)
    }

    private func bindingSubtitleText(for identity: BindingIdentity, in resolver: BindingLinkResolver) -> String? {
        switch identity.kind {
        case .keybind:
            guard let keybind = resolver.keybinds.first(where: { $0.id == identity.id }), keybind.isAssigned else { return nil }
            let combination = keybind.keyCombinationDescription
            return keybind.bypassTriggerKey ? combination : String(localized: "Trigger Key + \(combination)", comment: "A keybind's keys in the action picker, such as Trigger Key + ⌃A")
        case .gesture:
            guard let index = resolver.gestures.firstIndex(where: { $0.id == identity.id }) else { return nil }
            let gesture = resolver.gestures[index]
            if let name = gesture.displayName {
                guard gesture.effectiveActivationZone == .titlebar else { return name }
                let zone = gesture.effectiveActivationZone.displayName
                return String(localized: "\(name) (\(zone))", comment: "A gesture and where it is performed, in the action picker")
            }
            // Unnamed gestures that cycle show their steps instead
            guard cycleSteps(of: gesture, in: resolver) == nil else { return nil }
            return gesturePosition(index)
        case .radialMenu:
            let slots = resolver.radialMenuActions
            guard let index = slots.firstIndex(where: { $0.id == identity.id }) else { return nil }
            if index == slots.count - 1 { return WindowDirection.center.name }
            return String(localized: "Slot \(index + 1)", comment: "Numbered radial menu slot in the action picker, starting at 1")
        }
    }

    /// An unnamed cycling gesture's position and steps, with arrows between the steps.
    private func cycleSubtitle(for identity: BindingIdentity, in resolver: BindingLinkResolver) -> (text: Text, searchText: String)? {
        guard
            identity.kind == .gesture,
            let index = resolver.gestures.firstIndex(where: { $0.id == identity.id }),
            let steps = cycleSteps(of: resolver.gestures[index], in: resolver)
        else {
            return nil
        }

        let position = gesturePosition(index)
        let names = steps.map { $0.getName() }
        let arrow = Text(Image(systemName: "arrow.forward"))
        let summary = names.dropFirst().reduce(Text(names[0])) { $0 + Text(verbatim: " ") + arrow + Text(verbatim: " \($1)") }

        return (
            Text("\(Text(position)) · \(summary)", comment: "An unassigned gesture's position and the steps of its cycle, in the action picker"),
            ([position] + names).joined(separator: " ")
        )
    }

    private func cycleSteps(of gesture: GestureBinding, in resolver: BindingLinkResolver) -> [WindowAction]? {
        guard
            gesture.displayName == nil,
            let action = gesture.resolvedAction(with: resolver),
            action.direction == .cycle,
            let steps = action.cycleActions,
            !steps.isEmpty
        else {
            return nil
        }

        return steps
    }

    private func gesturePosition(_ index: Int) -> String {
        String(localized: "Gesture \(index + 1)", comment: "Position of an unassigned gesture in the Gestures settings list, starting at 1")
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
                    let subtitle = bindingSubtitle(for: identity, in: resolver)?.searchText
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
