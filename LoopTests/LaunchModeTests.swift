//
//  LaunchModeTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

import Foundation
@testable import Loop
import Testing

struct LaunchModeTests {
    private func decide(
        invokedName: String = "Loop",
        realExecutableName: String? = "Loop",
        parentPID: pid_t = 42,
        forcesCLI: Bool = false,
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) -> LaunchMode {
        LaunchMode.decide(
            invokedName: invokedName,
            realExecutableName: realExecutableName,
            parentPID: parentPID,
            forcesCLI: forcesCLI,
            arguments: arguments,
            environment: environment
        )
    }

    @Test func invokedNameTakesPrecedence() {
        #expect(decide(invokedName: "loop", parentPID: 1) == .cli)
        #expect(decide(invokedName: "custom-alias") == .cli)
        #expect(decide(realExecutableName: nil, parentPID: 1) == .gui)
        #expect(decide(realExecutableName: nil, environment: ["TERM": "xterm"]) == .cli)
    }

    @Test func launchdTakesPrecedence() {
        #expect(decide(parentPID: 1, forcesCLI: true, environment: ["TERM": "xterm"]) == .gui)
    }

    @Test func overrideForcesCLI() {
        #expect(decide(forcesCLI: true) == .cli)
        #expect(decide(forcesCLI: true, arguments: ["-NSDocumentRevisionsDebugMode"]) == .cli)
    }

    @Test func documentDebuggingTakesPrecedence() {
        #expect(decide(arguments: ["-NSDocumentRevisionsDebugMode", "YES"], environment: ["TERM": "xterm"]) == .gui)
    }

    @Test(arguments: ["SHLVL", "TERM", "TERM_PROGRAM", "PS1"])
    func shellEnvironmentSelectsCLI(variable: String) {
        #expect(decide(environment: [variable: "value"]) == .cli)
        #expect(decide(environment: [variable: ""]) == .gui)
    }

    @Test func defaultsToGUI() {
        #expect(decide() == .gui)
        #expect(decide(realExecutableName: nil) == .gui)
    }

    @Test func launchOnlyOpensWhenNoOtherInstanceRuns() {
        #expect(LaunchCommand.step(activated: true, otherInstanceRunning: true) == .done)
        #expect(LaunchCommand.step(activated: false, otherInstanceRunning: true) == .fail)
        #expect(LaunchCommand.step(activated: false, otherInstanceRunning: false) == .open)
    }
}
