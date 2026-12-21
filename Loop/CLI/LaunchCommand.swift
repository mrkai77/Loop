import AppKit
import ArgumentParser

struct LaunchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "launch", abstract: "Open Loop or activate an already running instance.")

    /// What `launch` does after trying to activate a running Loop
    enum Step: Equatable {
        case done
        case open
        case fail
    }

    /// Only opens this copy when no other Loop is running, since a new instance would quit the running one
    static func step(activated: Bool, otherInstanceRunning: Bool) -> Step {
        if activated {
            return .done
        }
        return otherInstanceRunning ? .fail : .open
    }

    func run() throws {
        let runningInstance = Self.otherRunningInstance()
        let activated = runningInstance?.activate(options: []) ?? false

        switch Self.step(activated: activated, otherInstanceRunning: !activated && Self.otherRunningInstance() != nil) {
        case .done:
            return
        case .fail:
            printCLIError("Couldn’t bring the running Loop to the front.")
            throw ExitCode(.failed)
        case .open:
            break
        }

        guard let bundle = LoopCLICommand.appBundle else {
            printCLIError("Couldn’t find the containing Loop app.")
            throw ExitCode(.failed)
        }

        // NSWorkspace calls its completion handler on a concurrent queue.
        let completion = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: bundle.bundleURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                printCLIError(error.localizedDescription)
                Darwin.exit(LoopAutomationErrorCode.failed.exitCode)
            }
            completion.signal()
        }
        completion.wait()
    }

    /// Skips this process, in case LaunchServices lists the CLI under Loop's bundle identifier
    private static func otherRunningInstance() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: PrivilegedHelperConstants.appBundleIdentifier)
            .first { $0.processIdentifier != getpid() && !$0.isTerminated }
    }
}
