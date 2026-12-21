//
//  ListCommand.swift
//  Loop
//
//  Created by Kai Azim on 2026-03-29.
//

import ArgumentParser

struct ListCommand: ParsableCommand, CLIRequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List " + LoopListSubject.allCases.map(\.pluralNoun).joinedAsAlternatives(),
        discussion: """
        Examples:
          \(LoopCLICommand.executableName) list actions
          \(LoopCLICommand.executableName) list keybinds
          \(LoopCLICommand.executableName) list windows --json

        \(LoopCLICommand.outputHelp)
        """
    )

    @Argument(help: ArgumentHelp("What to list", valueName: "subject"))
    var subject: LoopListSubject

    @OptionGroup
    var outputOptions: OutputOptions

    @OptionGroup
    var launchOptions: LaunchOptions

    func makeRequest() -> CLIRequest {
        CLIRequest(route: .list(subject))
    }
}

extension LoopListSubject: ExpressibleByArgument {}
