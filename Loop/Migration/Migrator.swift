//
//  Migrator.swift
//  Loop
//
//  Created by Kai Azim on 2024-03-22.
//

import Defaults
import Scribe
import SwiftUI

// MARK: - Saved Keybinds Format

/// Struct to represent the JSON contents of a Loop keybinds file.
struct SavedKeybindsFormat: Codable {
    let version: String?
    let triggerKey: Set<CGKeyCode>?
    let actions: [Keybind]

    /// Linked keybinds are saved as the action they run, with config IDs so links still find them after an import
    static func generate(from keybinds: [Keybind], triggerKey: Set<CGKeyCode>, resolver: BindingLinkResolver) -> SavedKeybindsFormat {
        let ids = LoopAutomationIdentity.cliIDs(of: .keybind, in: resolver)
        return SavedKeybindsFormat(
            version: Bundle.main.appVersion,
            triggerKey: triggerKey,
            actions: keybinds.map { keybind in
                Keybind(
                    configID: keybind.configID ?? ids[keybind.id],
                    keys: keybind.keys,
                    bypassTriggerKey: keybind.bypassTriggerKey,
                    target: .action(keybind.resolvedAction(with: resolver) ?? WindowAction(.noAction))
                )
            }
        )
    }

    /// The keybinds under new ids, keeping valid config IDs not already used by `taken` or earlier in the file.
    /// Config IDs are lowercased, as the CLI matches ids in any case
    func importedKeybinds(keepingConfigIDsNotIn taken: [Keybind] = [], reservingConfigIDs reserved: Set<String> = []) -> [Keybind] {
        let heldIDs = reserved.union(LoopAutomationIdentity.ids(for: taken, reserving: reserved))
        var usedIDs = Set(heldIDs.map { $0.lowercased() })
        let keybinds = actions.map { keybind in
            let configID: String? = if let id = keybind.configID?.lowercased(),
                                       LoopAutomationIdentity.isValidID(id), usedIDs.insert(id).inserted {
                id
            } else {
                nil
            }
            return Keybind(
                configID: configID,
                keys: keybind.keys,
                bypassTriggerKey: keybind.bypassTriggerKey,
                target: keybind.target.action.map { .action($0.detached()) } ?? keybind.target
            )
        }

        let source = BindingLinkResolver(keybinds: actions, gestures: [], radialMenuActions: [])
        let ids = Dictionary(zip(actions.map(\.id), keybinds.map(\.id))) { first, _ in first }
        return keybinds.map { keybind in
            var keybind = keybind
            keybind.target = remapLinks(in: keybind.target, from: source, to: ids)
            return keybind
        }
    }

    /// Imports keybinds in file order, skipping any that would take over an existing keybind
    func keybindsToMerge(
        with resolver: BindingLinkResolver,
        triggerKey: Set<CGKeyCode>,
        isTriggerSideDependent: Bool,
        cycleBackwardsOnShiftPressed: Bool = false
    ) -> [Keybind] {
        let existing = resolver.keybinds
        let reserved = resolver.linkedIDs(of: .keybind).union(LoopAutomationIdentity.legacyAliases(of: .keybind, in: resolver).keys)
        let imports = importedKeybinds(keepingConfigIDsNotIn: existing, reservingConfigIDs: reserved)
        var usedConflictKeys = Set(existing.compactMap {
            $0.conflictKey(triggerKey: triggerKey, isTriggerSideDependent: isTriggerSideDependent)
        })
        let snapshot = WindowActionCache.snapshot(
            linkResolver: resolver,
            triggerKey: triggerKey,
            isTriggerSideDependent: isTriggerSideDependent,
            cycleBackwardsOnShiftPressed: cycleBackwardsOnShiftPressed
        )
        let backwardCycleKeys = snapshot.backwardCycleKeys
        let backwardCycleKeysWithTrigger = Set(backwardCycleKeys.map { $0.union(triggerKey).baseModifiers })
        let accepted = imports.filter { keybind in
            guard keybind.isAssigned else { return true }
            guard let conflictKey = keybind.conflictKey(triggerKey: triggerKey, isTriggerSideDependent: isTriggerSideDependent) else { return false }
            let cycleKeys = keybind.bypassTriggerKey ? backwardCycleKeysWithTrigger : backwardCycleKeys
            guard !cycleKeys.contains(keybind.keys) else { return false }
            // Skip a normal keybind if it would take priority over an existing bypass keybind
            let effectiveKeys = keybind.effectiveKeys(triggerKey: triggerKey).baseModifiers
            if !keybind.bypassTriggerKey, snapshot.bypassedActionsByKeybind[effectiveKeys] != nil {
                return false
            }
            return usedConflictKeys.insert(conflictKey).inserted
        }
        let skipped = Set(imports.map(\.identity)).subtracting(accepted.map(\.identity))
        if skipped.isEmpty { return accepted }

        let importResolver = BindingLinkResolver(keybinds: imports, gestures: resolver.gestures, radialMenuActions: resolver.radialMenuActions)
        return accepted.compactMap { keybind in
            guard let target = keybind.target.removingLinks(to: skipped, .unlink, with: importResolver) else { return nil }
            var keybind = keybind
            keybind.target = target
            return keybind
        }
    }

    func keybindsToReplace(with resolver: BindingLinkResolver) -> [Keybind] {
        let danglingIDs = resolver.linkedIDs(of: .keybind).filter {
            resolver.identity(of: BindingLink(.keybind, id: $0)) == nil
        }
        return importedKeybinds(reservingConfigIDs: danglingIDs)
    }

    /// Links within the file follow the imported keybind even if its config ID changes
    private func remapLinks(in target: BindingTarget, from source: BindingLinkResolver, to ids: [UUID: UUID]) -> BindingTarget {
        switch target {
        case let .link(link):
            guard link.kind == .keybind else { return target }
            let identity = source.identity(of: link) ?? source.keybinds.first {
                $0.configID?.lowercased() == link.id.lowercased()
            }?.identity
            guard let identity, let id = ids[identity.id] else { return target }
            return .link(BindingLink(link.kind, id: id.uuidString))
        case var .action(action):
            action.cycle = action.cycle?.map { step in
                CycleStep(id: step.id, target: remapLinks(in: step.target, from: source, to: ids))
            }
            return .action(action)
        }
    }
}

// MARK: - Migrator

enum MigratorError: LocalizedError {
    case keybindsEmpty
    case failedToConvertToString
    case mainWindowNotAvailableForPanel
    case fileSelectionCancelled
    case directorySelectionCancelled
    case failedToReadFile

    var errorDescription: String? {
        switch self {
        case .keybindsEmpty:
            "Keybinds are empty."
        case .failedToConvertToString:
            "Failed to convert keybinds to string."
        case .mainWindowNotAvailableForPanel:
            "Main window not available for panel."
        case .fileSelectionCancelled:
            "File selection was cancelled."
        case .directorySelectionCancelled:
            "Directory selection was cancelled."
        case .failedToReadFile:
            "Failed to read file."
        }
    }
}

/// Adds functionality for saving, loading, and managing window actions.
@Loggable(style: .static)
enum Migrator {
    private static var documentsDirectory: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    /// Presents a prompt to export current keybinds to a JSON file.
    static func exportPrompt(onSuccess: () -> ()) async throws {
        // Check if there are any keybinds to export.
        guard !Defaults[.keybinds].isEmpty else {
            await showAlert(
                String(
                    localized: "No Keybinds Have Been Set",
                    comment: "Title for an alert shown when the user tries to export keybinds but none exist."
                ),
                informativeText: String(
                    localized: "You can't export something that doesn't exist!",
                    comment: "Description for an alert shown when the user tries to export keybinds but none exist."
                )
            )

            throw MigratorError.keybindsEmpty
        }

        let directoryURL = try await getSaveDirectoryURL()
        let keybinds = SavedKeybindsFormat.generate(from: Defaults[.keybinds], triggerKey: Defaults[.triggerKey], resolver: .current)
        try await saveKeybinds(keybinds, in: directoryURL)

        onSuccess()
    }

    /// Presents a prompt to import keybinds from a JSON file.
    static func importPrompt(onSuccess: () -> ()) async throws {
        let fileURL = try await getKeybindsFileURL()
        let jsonString = try String(contentsOf: fileURL)

        do {
            try await importKeybinds(from: jsonString, onSuccess: onSuccess)
        } catch {
            if case MigratorError.failedToReadFile = error {
                await showAlert(
                    .init(
                        localized: "Error reading keybinds alert title",
                        defaultValue: "Couldn’t Import Keybinds"
                    ),
                    informativeText: .init(
                        localized: "Error reading keybinds alert description",
                        defaultValue: "Make sure the file you selected is in the correct format."
                    )
                )
            } else {
                throw error
            }
        }
    }
}

// MARK: Migrator + Export

private extension Migrator {
    /// Presents a save panel to select a directory for exporting keybinds.
    @MainActor
    static func getSaveDirectoryURL() async throws -> URL {
        let savePanel = NSSavePanel()
        savePanel.directoryURL = Defaults[.lastMigratorURL] ?? documentsDirectory
        savePanel.title = .init(localized: "Export Keybinds")
        savePanel.nameFieldStringValue = "Loop Keybinds.json"
        savePanel.canCreateDirectories = true
        savePanel.showsTagField = false

        let result = await savePanel.begin()

        guard result == .OK, let selectedFileURL = savePanel.url else {
            throw MigratorError.directorySelectionCancelled
        }

        // Save the last used directory for future exports
        Defaults[.lastMigratorURL] = selectedFileURL.deletingLastPathComponent()

        return selectedFileURL
    }

    /// Saves the keybinds in the specified directory URL.
    private static func saveKeybinds(_ keybinds: SavedKeybindsFormat, in directoryURL: URL) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Convert to a dictionary we can manipulate before final encoding
        var rootDict = try JSONSerialization.jsonObject(
            with: encoder.encode(keybinds),
            options: [.mutableContainers]
        ) as! [String: Any]

        // Process trigger key if present
        if var triggerKey = rootDict["triggerKey"] as? [CGKeyCode] {
            triggerKey.sort()
            rootDict["triggerKey"] = triggerKey
        }

        // Process actions array
        if var actions = rootDict["actions"] as? [[String: Any]] {
            // First ensure all keybind arrays are sorted
            for i in 0 ..< actions.count {
                // Sort the keybind array in each action
                if var keybind = actions[i]["keybind"] as? [CGKeyCode] {
                    keybind.sort()
                    actions[i]["keybind"] = keybind
                }

                // Handle nested cycle actions if present
                if var cycle = actions[i]["cycle"] as? [[String: Any]] {
                    // For each action in the cycle
                    for j in 0 ..< cycle.count {
                        // Sort the keybind array in each cycle action
                        if var cycleKeybind = cycle[j]["keybind"] as? [CGKeyCode] {
                            cycleKeybind.sort()
                            cycle[j]["keybind"] = cycleKeybind
                        }
                    }
                    actions[i]["cycle"] = cycle
                }
            }

            // Sort the actions array by direction and keybind for a consistent ordering
            actions.sort { first, second -> Bool in
                // First compare by direction
                let firstDir = first["direction"] as? String ?? ""
                let secondDir = second["direction"] as? String ?? ""

                if firstDir != secondDir {
                    return firstDir < secondDir
                }

                // If directions are equal, compare by name (if present)
                let firstName = first["name"] as? String ?? ""
                let secondName = second["name"] as? String ?? ""

                if firstName != secondName {
                    return firstName < secondName
                }

                // If names are equal or empty, compare by keybind
                let firstKeybind = first["keybind"] as? [CGKeyCode] ?? []
                let secondKeybind = second["keybind"] as? [CGKeyCode] ?? []

                // Convert keybinds to strings for comparison
                let firstKeyStr = firstKeybind.map { String($0) }.joined(separator: "-")
                let secondKeyStr = secondKeybind.map { String($0) }.joined(separator: "-")

                return firstKeyStr < secondKeyStr
            }

            rootDict["actions"] = actions
        }

        // Convert back to JSON data with our sorted arrays
        let sortedData = try JSONSerialization.data(
            withJSONObject: rootDict,
            options: [.prettyPrinted, .sortedKeys]
        )

        guard let json = String(data: sortedData, encoding: .utf8) else {
            throw MigratorError.failedToConvertToString
        }

        try json.write(
            to: directoryURL,
            atomically: true,
            encoding: .utf8
        )
    }
}

// MARK: Migrator + Import

private extension Migrator {
    /// Presents a file picker to select a keybinds file.
    @MainActor
    static func getKeybindsFileURL() async throws -> URL {
        let openPanel = NSOpenPanel()
        openPanel.directoryURL = Defaults[.lastMigratorURL] ?? documentsDirectory
        openPanel.title = .init(localized: "Choose a Keybinds File")
        openPanel.allowedContentTypes = [.json]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false

        let result = await openPanel.begin()

        guard result == .OK, let selectedFileURL = openPanel.url else {
            throw MigratorError.fileSelectionCancelled
        }

        // Save the last used directory for future imports
        Defaults[.lastMigratorURL] = selectedFileURL.deletingLastPathComponent()

        return selectedFileURL
    }

    /// Imports keybinds from a JSON string.
    private static func importKeybinds(from jsonString: String, onSuccess: () -> ()) async throws {
        guard let data = jsonString.data(using: .utf8) else {
            throw MigratorError.failedToReadFile
        }

        // First, try to import the general Loop keybinds format.
        do {
            let savedData = try importLoopKeybinds(from: data)
            await updateDefaults(with: savedData, onSuccess: onSuccess)
            return
        } catch {
            log.error("Error importing Loop keybinds: \(error)")
        }

        // If that fails, try to import the old Loop (pre 1.2.0) keybinds format.
        do {
            let savedData = try importLoopLegacyKeybinds(from: data)
            await updateDefaults(with: savedData, onSuccess: onSuccess)
            return
        } catch {
            log.error("Error importing Loop (pre 1.2.0) keybinds: \(error)")
        }

        // If that fails, try to import the Rectangle keybinds format.
        do {
            let savedData = try importRectangleKeybinds(from: data)
            await updateDefaults(with: savedData, onSuccess: onSuccess)
            return
        } catch {
            log.error("Error importing Rectangle keybinds: \(error)")
        }

        // If all attempts fail, show an error alert.
        throw MigratorError.failedToReadFile
    }

    /// Tries to import Loop's keybinds format.
    static func importLoopKeybinds(from data: Data) throws -> SavedKeybindsFormat {
        let decoder = Keybind.fileDecoder()
        let keybinds = try decoder.decode(SavedKeybindsFormat.self, from: data)
        return keybinds
    }

    /// Tries to import Loop's old (pre 1.2.0) keybinds format.
    static func importLoopLegacyKeybinds(from data: Data) throws -> SavedKeybindsFormat {
        let decoder = Keybind.fileDecoder()
        let keybinds = try decoder.decode([Keybind].self, from: data)
        return SavedKeybindsFormat(version: nil, triggerKey: nil, actions: keybinds)
    }

    /// Tries to import Rectangle's keybinds format.
    static func importRectangleKeybinds(from data: Data) throws -> SavedKeybindsFormat {
        let keybinds = try RectangleTranslationLayer.importKeybinds(from: data)
        return SavedKeybindsFormat(version: nil, triggerKey: nil, actions: keybinds)
    }

    // MARK: Saving Imports

    /// Updates the app's defaults with the imported keybinds.
    @MainActor
    static func updateDefaults(with savedData: SavedKeybindsFormat, onSuccess: () -> ()) async {
        if Defaults[.keybinds].isEmpty {
            replaceKeybinds(with: savedData)
            onSuccess()
        } else {
            let result = await showAlertForImportDecision()

            switch result {
            case .merge:
                mergeKeybinds(with: savedData)
                onSuccess()
            case .erase:
                replaceKeybinds(with: savedData)
                onSuccess()
            case .cancel:
                // No action needed, no notification should be posted
                break
            }
        }
    }

    @MainActor
    private static func mergeKeybinds(with savedData: SavedKeybindsFormat) {
        let resolver = BindingLinkResolver.current
        let newKeybinds = savedData.keybindsToMerge(
            with: resolver,
            triggerKey: Defaults[.triggerKey],
            isTriggerSideDependent: Defaults[.sideDependentTriggerKey],
            cycleBackwardsOnShiftPressed: Defaults[.cycleBackwardsOnShiftPressed]
        )
        guard !newKeybinds.isEmpty else { return }

        let merged = BindingLinkResolver(
            keybinds: resolver.keybinds + newKeybinds,
            gestures: resolver.gestures,
            radialMenuActions: resolver.radialMenuActions,
            savedRadialMenuActions: resolver.savedRadialMenuActions
        )
        let mergedIDs = LoopAutomationIdentity.cliIDs(of: .keybind, in: merged)
        let linkedIDs = merged.linkedIDs(of: .keybind)
        // Saving a derived ID must not give a dangling link a target
        let changedIDs = LoopAutomationIdentity.cliIDs(of: .keybind, in: resolver)
            .filter { mergedIDs[$0.key] != $0.value && !linkedIDs.contains($0.value) }
        let existing = LoopAutomationIdentity.keepingConfigIDs(changedIDs, in: resolver.keybinds)
        Defaults[.keybinds] = existing + newKeybinds
    }

    @MainActor
    static func replaceKeybinds(with savedData: SavedKeybindsFormat) {
        let keybinds = savedData.keybindsToReplace(with: .current)
        BindingStore.unlinkBeforeReplacing(with: keybinds)
        if let triggerKey = savedData.triggerKey {
            Defaults[.triggerKey] = triggerKey
        }
        Defaults[.keybinds] = keybinds
    }

    /// Presents a decision alert for how to handle imported keybinds.
    static func showAlertForImportDecision() async -> ImportDecision {
        let response = await showAlert(
            .init(localized: "Import Keybinds"),
            informativeText: .init(localized: "Do you want to merge or erase existing keybinds?"),
            buttons: [
                .init(localized: "Import keybinds: merge", defaultValue: "Merge"),
                .init(localized: "Import keybinds: erase", defaultValue: "Replace"),
                .init(localized: "Import keybinds: cancel", defaultValue: "Cancel")
            ]
        )

        switch response {
        case .alertFirstButtonReturn:
            return .merge
        case .alertSecondButtonReturn:
            return .erase
        default:
            return .cancel
        }
    }

    /// Utility function to show an alert with a completion handler.
    @MainActor
    @discardableResult
    static func showAlert(
        _ messageText: String,
        informativeText: String,
        buttons: [String] = []
    ) async -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = messageText
        alert.informativeText = informativeText
        buttons.forEach { alert.addButton(withTitle: $0) }

        // Reference: https://x.com/leoshimo/status/1975642593569738755
        if #available(macOS 26.0, *) {
            alert.buttons.first?.tintProminence = .primary
        }

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            return await alert.beginSheetModal(for: window)
        } else {
            return alert.runModal()
        }
    }

    /// Enum to represent the decision made in the import decision alert.
    enum ImportDecision {
        case merge, erase, cancel
    }
}
