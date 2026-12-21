//
//  LoopLauncher.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import AppKit
import os

/// Finds or opens the Loop app, for `loop launch` and for starting Loop on a command's first call
enum LoopLauncher {
    /// Skips this process, in case LaunchServices lists the CLI under Loop's bundle identifier
    static func otherRunningInstance() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: PrivilegedHelperConstants.appBundleIdentifier)
            .first { $0.processIdentifier != getpid() && !$0.isTerminated }
    }

    /// In the background, Loop opens without taking focus or showing its settings window.
    /// Waits for LaunchServices to finish opening Loop, or at most `timeout` seconds when given
    static func open(_ appURL: URL? = nil, inBackground: Bool, waitingAtMost timeout: TimeInterval? = nil) throws(LoopAutomationError) {
        guard let appURL = appURL ?? LoopCLICommand.appBundle?.bundleURL else {
            throw LoopAutomationError(.unavailable, message: "Couldn’t find the containing Loop app.")
        }

        let configuration = NSWorkspace.OpenConfiguration()
        if inBackground {
            configuration.activates = false
            configuration.arguments = ["-LoopStartedByCommandLine"]
        }

        // NSWorkspace calls its completion handler on a concurrent queue.
        let completion = DispatchSemaphore(value: 0)
        let failure = OSAllocatedUnfairLock<String?>(initialState: nil)
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
            failure.withLock { $0 = error?.localizedDescription }
            completion.signal()
        }
        if let timeout {
            // A request still pending at the limit is left to the caller's own deadline
            guard completion.wait(timeout: .now() + timeout) == .success else { return }
        } else {
            completion.wait()
        }
        if let message = failure.withLock({ $0 }) {
            throw LoopAutomationError(.unavailable, message: message)
        }
    }
}
