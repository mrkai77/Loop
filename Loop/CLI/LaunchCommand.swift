//
//  LaunchCommand.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import ArgumentParser

struct LaunchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "launch", abstract: "Open Loop and show its settings")

    func run() throws {
        // Reopening the running copy shows its settings, where opening this one would replace it
        do {
            try LoopLauncher.open(LoopLauncher.otherRunningInstance()?.bundleURL, inBackground: false)
        } catch {
            printCLIError(error.message)
            throw ExitCode(.failed)
        }
    }
}
