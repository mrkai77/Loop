//
//  PrivilegedHelperConstants.swift
//  Loop
//
//  Created by Kai Azim on 2026-02-23.
//

import Foundation

enum PrivilegedHelperConstants {
    static let helperExecutableName = "LoopPrivilegedHelper"
    static let serviceName = "com.MrKai77.Loop.PrivilegedHelperJob"
    static let appBundleIdentifier = "com.MrKai77.Loop"
    static let authorizedClientRequirement = "identifier \"com.MrKai77.Loop\" and anchor apple generic and certificate leaf[subject.OU] = \"5F967GYF84\""

    static let appExecutableName = "Loop"
    /// The command-line tool is the app's main executable, so it uses the authenticated app identity.
    static let commandLineToolRequirement = authorizedClientRequirement

    static let commandLineToolSymlinkName = "loop"
    static let commandLineToolInstallDirectory = "/usr/local/bin"

    static var commandLineToolInstallDirectoryURL: URL {
        URL(fileURLWithPath: commandLineToolInstallDirectory, isDirectory: true)
    }

    static var commandLineToolSymlinkURL: URL {
        commandLineToolInstallDirectoryURL.appendingPathComponent(commandLineToolSymlinkName, isDirectory: false)
    }

    static func commandLineToolURL(inBundle bundleURL: URL) -> URL {
        let executableName = Bundle(url: bundleURL)?.executableURL?.lastPathComponent ?? appExecutableName
        return LoopSupportPaths.canonical(
            bundleURL
                .appendingPathComponent("Contents/MacOS", isDirectory: true)
                .appendingPathComponent(executableName, isDirectory: false)
        )
    }

    /// The app bundle around its `Loop` executable. Any app name matches, since Loop may be renamed.
    static func appBundleURL(containingCommandLineTool url: URL) -> URL? {
        let components = url.pathComponents
        guard components.count >= 4,
              components.suffix(3) == ["Contents", "MacOS", appExecutableName],
              components[components.count - 4].hasSuffix(".app")
        else {
            return nil
        }

        return url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func classifyCommandLineToolLink(destinationURL: URL, isOwnedByRoot: Bool, bundleIdentifier: (URL) -> String?) -> CommandLineToolLinkState {
        let originalDestinationURL = destinationURL.standardizedFileURL
        guard let bundleURL = appBundleURL(containingCommandLineTool: originalDestinationURL),
              bundleIdentifier(bundleURL) == nil || bundleIdentifier(bundleURL) == appBundleIdentifier
        else {
            return .occupied
        }
        return .loopManaged(destinationURL: LoopSupportPaths.canonical(originalDestinationURL), isOwnedByRoot: isOwnedByRoot)
    }

    static func classifyCommandLineToolLink(destinationURL: URL, isOwnedByRoot: Bool, fileManager: FileManager = .default) -> CommandLineToolLinkState {
        classifyCommandLineToolLink(destinationURL: destinationURL, isOwnedByRoot: isOwnedByRoot) { bundleURL in
            guard fileManager.fileExists(atPath: bundleURL.path) else { return nil }
            return Bundle(url: bundleURL)?.bundleIdentifier ?? ""
        }
    }

    /// Inspects the entry at `commandLineToolSymlinkURL` without following it
    static func commandLineToolLinkState(fileManager: FileManager = .default) throws -> CommandLineToolLinkState {
        let linkPath = commandLineToolSymlinkURL.path

        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fileManager.attributesOfItem(atPath: linkPath)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        }

        guard attributes[.type] as? FileAttributeType == .typeSymbolicLink else {
            return .occupied
        }

        // Read the raw target, which stays readable when the target is gone. It isn't resolved here, so the classifier checks the path the link names, not wherever that path leads.
        let rawTarget = try fileManager.destinationOfSymbolicLink(atPath: linkPath)
        let destinationURL = URL(fileURLWithPath: rawTarget, relativeTo: commandLineToolInstallDirectoryURL).standardizedFileURL

        let isOwnedByRoot = (attributes[.ownerAccountID] as? NSNumber)?.intValue == 0
        return classifyCommandLineToolLink(destinationURL: destinationURL, isOwnedByRoot: isOwnedByRoot, fileManager: fileManager)
    }
}

enum CommandLineToolLinkState: Equatable {
    case missing
    /// A symlink to Loop's main executable inside an app bundle
    case loopManaged(destinationURL: URL, isOwnedByRoot: Bool)
    case occupied
}
