//
//  LoopAutomationIdentity.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-22.
//

import Foundation

/// How the CLI and URLs name actions and bindings.
/// These match the ids Loop will write to its settings file, so a handle like `keybind:portrait` keeps working after the move.
enum LoopAutomationIdentity {
    /// `HTTPServer` becomes `http-server`, and `macOSCenter` becomes `macos-center`
    static func kebabCase(_ text: String) -> String {
        let characters = Array(text.folding(options: .diacriticInsensitive, locale: nil))
        var words: [String] = []
        var word = ""

        for (index, character) in characters.enumerated() {
            guard character.isASCII, character.isLetter || character.isNumber else {
                if !word.isEmpty {
                    words.append(word)
                    word = ""
                }
                continue
            }

            let startsLowercaseRun = index + 1 < characters.count && characters[index + 1].isASCII && characters[index + 1].isLowercase
            let changesBetweenDigitsAndLetters = word.last.map { $0.isNumber != character.isNumber } ?? false
            if (character.isUppercase && startsLowercaseRun) || changesBetweenDigitsAndLetters, !word.isEmpty {
                words.append(word)
                word = ""
            }

            word.append(character.lowercased())
        }

        if !word.isEmpty {
            words.append(word)
        }

        return words.joined(separator: "-")
    }

    /// ASCII letters, digits, `-` and `_`, as Loop's settings file allows
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// A repeated `halves` becomes `halves-2`
    static func nextFreeID(_ id: String, taken: Set<String>) -> String {
        guard taken.contains(id) else {
            return id
        }

        var suffix = 2
        while taken.contains("\(id)-\(suffix)") {
            suffix += 1
        }
        return "\(id)-\(suffix)"
    }

    /// The id the CLI shows for each of `kind`'s bindings. Gestures that open the radial menu can't be run, so they have none
    static func cliIDs(of kind: LoopBindingKind, in resolver: BindingLinkResolver) -> [UUID: String] {
        let reserved = resolver.linkedIDs(of: kind).union(legacyAliases(of: kind, in: resolver).keys)
        return switch kind {
        case .keybind: cliIDs(for: resolver.keybinds, reserving: reserved)
        case .gesture: cliIDs(for: resolver.gestures.filter { $0.bindingTarget != nil }, reserving: reserved)
        case .radialMenu: cliIDs(for: resolver.radialMenuActions, reserving: reserved)
        }
    }

    /// Localized IDs older versions published for the shipped bindings
    static func legacyAliases(of kind: LoopBindingKind, in resolver: BindingLinkResolver) -> [String: String] {
        switch kind {
        case .keybind: legacyAliases(for: Keybind.defaults, in: resolver.keybinds)
        case .gesture: [:]
        case .radialMenu: legacyAliases(for: RadialMenuBinding.defaults, in: resolver.radialMenuActions)
        }
    }

    static func legacyAliases<Binding: ActionBinding>(for defaults: [Binding], in bindings: [Binding]) -> [String: String] {
        let configIDs = Set(bindings.compactMap(\.configID))
        let oldIDs = ids(for: defaults.map { binding in
            var binding = binding
            binding.configID = nil
            return binding
        })
        return Dictionary(uniqueKeysWithValues: zip(oldIDs, defaults).compactMap { oldID, binding in
            guard let configID = binding.configID, configID != oldID, configIDs.contains(configID) else { return nil }
            return (oldID, configID)
        })
    }

    private static func cliIDs(for bindings: [some ActionBinding], reserving reserved: Set<String>) -> [UUID: String] {
        Dictionary(zip(bindings.map(\.id), ids(for: bindings, reserving: reserved))) { first, _ in first }
    }

    /// Each binding's config ID, or else the first id from its action that's still free
    static func ids(for bindings: [some ActionBinding], reserving reserved: Set<String> = []) -> [String] {
        var taken = reserved.union(bindings.compactMap(\.configID))
        return bindings.map { binding in
            if let configID = binding.configID {
                return configID
            }

            let id = nextFreeID(idStem(binding.bindingTarget), taken: taken)
            taken.insert(id)
            return id
        }
    }

    static func keepingConfigIDs<Binding: ActionBinding>(_ ids: [UUID: String], in bindings: [Binding]) -> [Binding] {
        bindings.map { binding in
            var binding = binding
            binding.configID = binding.configID ?? ids[binding.id]
            return binding
        }
    }

    /// A custom, stash or cycle action's name, else its action's key, like the settings file
    private static func idStem(_ target: BindingTarget?) -> String {
        guard let action = target?.action else {
            return "link"
        }

        if [.custom, .stash, .cycle].contains(action.direction), let name = action.name {
            let stem = kebabCase(name)
            if !stem.isEmpty {
                return stem
            }
        }

        return action.direction.automationKey
    }
}
