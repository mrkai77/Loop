//
//  LoopCLI.swift
//  Loop
//
//  Created by Kai Azim on 2026-03-18.
//

import ArgumentParser
import Foundation

struct LoopCLICommand: ParsableCommand {
    /// Display the invoked name, using lowercase `loop` for the main executable
    static let executableName: String = {
        let name = ProcessExecutable.invokedName
        return name == (ProcessExecutable.resolvedURL?.lastPathComponent ?? PrivilegedHelperConstants.appExecutableName) ? "loop" : name
    }()

    static let configuration = CommandConfiguration(
        commandName: executableName,
        // No abstract, so the help starts with the tagline instead of an "OVERVIEW:" label
        discussion: """
        Window management made elegant.

        Run '\(executableName) launch' to open Loop.

        Examples:
          \(executableName) list actions
          \(executableName) run right-half
          \(executableName) run keybind:portrait
          \(executableName) list windows --json
        """,
        version: version,
        subcommands: [ListCommand.self, RunCommand.self, LaunchCommand.self]
    )

    /// `main()`, except the top-level help starts with the tagline. ArgumentParser prints an empty "OVERVIEW:" line
    /// for a command without an abstract.
    static func runFromCommandLine() -> Never {
        do {
            var command = try parseAsRoot()
            try command.run()
            exit()
        } catch {
            let message = fullMessage(for: error)
            let lines = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard exitCode(for: error) == .success,
                  lines.count == 2,
                  lines[0].trimmingCharacters(in: .whitespaces) == "OVERVIEW:"
            else {
                exit(withError: error)
            }

            // Only on a terminal, so piped help stays plain text, and blue unless colors are turned off
            if isatty(STDOUT_FILENO) != 0 {
                let blue = "\u{001B}[34m"
                let defaultColor = "\u{001B}[39m"
                print(CLIOutputFormatter.usesColor(on: STDOUT_FILENO) ? blue + banner + defaultColor : banner)
            }
            print(lines[1])
            exit()
        }
    }

    private static let banner = #"""
       __
      / /  ___  ___  ___
     / /__/ _ \/ _ \/ _ \
    /____/\___/\___/ .__/
                  /_/

    """#

    /// Ends the help of each command that talks to Loop
    static let outputHelp = """
    Output: aligned tables in a terminal, tab-separated lines without a header when piped, or JSON with --json. Errors go to stderr, except with --json, where Loop's error is printed to stdout as JSON. Mistyped commands and options always print to stderr.

    Exit codes: 0 on success, \(EXIT_FAILURE) when the command fails, \(EX_USAGE) for invalid usage, \(EX_UNAVAILABLE) when Loop can't run commands, such as when it isn't running, and \(EX_TEMPFAIL) when Loop doesn't respond in time.
    """

    /// The installed tool lives inside Loop.app, so this is the version of the Loop it belongs to
    private static var version: String {
        guard let bundle = appBundle, let version = bundle.appVersion else {
            return "unknown (not inside Loop.app)"
        }

        return bundle.appBuild.map { "\(version) (\($0))" } ?? version
    }

    /// `Bundle.main` doesn't follow the `/usr/local/bin/loop` symlink, so this resolves the executable's real path first
    static var appBundle: Bundle? {
        ProcessExecutable.resolvedURL
            .flatMap(PrivilegedHelperConstants.appBundleURL(containingCommandLineTool:))
            .flatMap(Bundle.init(url:))
    }
}

// MARK: - Requests

protocol CLIRequestCommand: ParsableCommand {
    var outputOptions: OutputOptions { get }
    var launchOptions: LaunchOptions { get }
    func makeRequest() -> CLIRequest
}

extension CLIRequestCommand {
    func run() throws {
        let response: CLIResponse
        do {
            response = try LoopSocketClient().send(makeRequest(), noLaunch: launchOptions.noLaunch)
        } catch {
            if outputOptions.json {
                print(LoopAutomationJSON.encodeString(LoopAutomationResponse(error: error)))
            } else {
                printCLIError(error.message)
            }
            throw ExitCode(error.code)
        }

        if outputOptions.json {
            print(response.rawOutput)
            if !response.isSuccess {
                throw ExitCode(response.automationError?.code ?? .failed)
            }
            return
        }

        let formatter = CLIOutputFormatter(executableName: LoopCLICommand.executableName)
        guard response.isSuccess else {
            printCLIError(formatter.errorMessage(from: response))
            throw ExitCode(response.automationError?.code ?? .failed)
        }

        if let output = formatter.format(response) {
            print(output)
        }
    }
}

func printCLIError(_ message: String) {
    let label = LoopAutomationText("Error:", style: .failure)
    let styledLabel = CLIOutputFormatter.usesColor(on: STDERR_FILENO) ? label.ansiText : label.plainText
    FileHandle.standardError.write(Data("\(styledLabel) \(message)\n".utf8))
}

extension ExitCode {
    init(_ code: LoopAutomationErrorCode) {
        self.init(code.exitCode)
    }
}

// MARK: - Shared Options

struct LaunchOptions: ParsableArguments {
    @Flag(name: .customLong("no-launch"), help: "Fail if Loop is not listening instead of starting it automatically")
    var noLaunch = false
}

struct OutputOptions: ParsableArguments {
    @Flag(name: .customLong("json"), help: "Print JSON instead of human-readable text")
    var json = false
}

/// The CLI's spelling of `LoopTargetOptions`
struct TargetArguments: ParsableArguments {
    @Option(name: .customLong("window-id"), help: ArgumentHelp("Act on a window from '\(LoopCLICommand.executableName) list windows'", valueName: "id"))
    var windowID: UInt32?

    @Option(name: .customLong("bundle-id"), help: ArgumentHelp("Act on an app's frontmost window, opening the app if needed", valueName: "bundle-id"))
    var bundleID: String?

    @Option(name: .customLong("screen-id"), help: ArgumentHelp("Use a screen from '\(LoopCLICommand.executableName) list screens'", valueName: "id"))
    var screenID: UInt32?

    var options: LoopTargetOptions {
        LoopTargetOptions(windowID: windowID, bundleID: bundleID, screenID: screenID)
    }

    func validate() throws {
        switch options.problem {
        case .windowAndBundleID:
            throw ValidationError("--window-id and --bundle-id can’t be used together")
        case .emptyBundleID:
            throw ValidationError("--bundle-id can’t be empty")
        case nil:
            break
        }
    }
}

extension [String] {
    /// "a, b or c", for help text
    func joinedAsAlternatives() -> String {
        guard let last, count > 1 else {
            return first ?? ""
        }

        return dropLast().joined(separator: ", ") + " or " + last
    }
}
