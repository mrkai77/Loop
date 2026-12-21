//
//  LaunchMode.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import Foundation

/// Whether this process runs as the app or the `loop` command line tool, since both share one binary
enum LaunchMode {
    case cli
    case gui

    /// Checks each rule in order and stops at the first that applies
    static func decide(
        invokedName: String,
        realExecutableName: String?,
        parentPID: pid_t,
        forcesCLI: Bool,
        arguments: [String],
        environment: [String: String]
    ) -> Self {
        // Run through the `loop` link
        if let realExecutableName, invokedName != realExecutableName {
            return .cli
        }
        // Launched by launchd, so from LaunchServices or as a login item
        if parentPID == 1 {
            return .gui
        }
        // `LOOP_BE_CLI`, mainly for debugging
        if forcesCLI {
            return .cli
        }
        // Xcode's Run passes this, and runs Loop from a shell environment
        if arguments.contains("-NSDocumentRevisionsDebugMode") {
            return .gui
        }
        // Started from a terminal
        if ["SHLVL", "TERM", "TERM_PROGRAM", "PS1"].contains(where: { environment[$0]?.isEmpty == false }) {
            return .cli
        }
        return .gui
    }

    static func current() -> Self {
        decide(
            invokedName: ProcessExecutable.invokedName,
            realExecutableName: ProcessExecutable.resolvedURL?.lastPathComponent,
            parentPID: getppid(),
            forcesCLI: ProcessInfo.processInfo.isEnvironmentFlagEnabled("LOOP_BE_CLI"),
            arguments: CommandLine.arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }
}

/// Executable paths shared by the entry point and CLI
enum ProcessExecutable {
    static var invokedName: String {
        URL(fileURLWithPath: CommandLine.arguments.first ?? PrivilegedHelperConstants.appExecutableName).lastPathComponent
    }

    static var resolvedURL: URL? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else {
            return nil
        }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
    }
}
