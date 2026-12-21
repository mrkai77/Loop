//
//  LoopSocketClient.swift
//  Loop
//
//  Created by Kai Azim on 2026-03-29.
//

import Foundation

final class LoopSocketClient {
    /// Past Loop's own command timeout, so Loop can still report it
    private static let receiveTimeout = LoopAutomationJSON.commandTimeout + .seconds(5)
    /// Far past any real response, so a misbehaving peer can't use up memory
    private static let maxResponseSize = 16 * 1024 * 1024

    func send(_ request: CLIRequest, noLaunch: Bool) throws(LoopAutomationError) -> CLIResponse {
        let fileDescriptor = try connectToLoop(noLaunch: noLaunch)
        defer { close(fileDescriptor) }

        LoopSocketIO.configure(fileDescriptor, timeout: Self.receiveTimeout)

        do {
            try LoopSocketIO.write(request.url.absoluteString, to: fileDescriptor)
            shutdown(fileDescriptor, SHUT_WR)
        } catch {
            throw LoopAutomationError(.unavailable, message: "Couldn’t send the command to Loop: \(LoopSocketIO.description(of: error))")
        }

        let response: String
        do {
            response = try LoopSocketIO.readToEnd(from: fileDescriptor, limit: Self.maxResponseSize)
        } catch POSIXError.EAGAIN {
            throw LoopAutomationError(.timeout, message: "Loop didn’t respond in time, so the action may still complete")
        } catch {
            throw LoopAutomationError(.unavailable, message: "Couldn’t read Loop’s response: \(LoopSocketIO.description(of: error))")
        }

        guard !response.isEmpty else {
            throw LoopAutomationError(.unavailable, message: "Loop closed the connection without responding")
        }

        // Cut short or from a different version, so `--json` never prints something scripts can't parse
        let cliResponse = CLIResponse(rawOutput: response)
        guard cliResponse.automationResponse != nil else {
            throw LoopAutomationError(.unavailable, message: "Loop’s response couldn’t be read. Make sure Loop is up to date, then try again.")
        }

        return cliResponse
    }

    private enum ConnectionAttempt {
        case connected(Int32)
        case failed(Int32)
    }

    private func connectOnce() throws(LoopAutomationError) -> ConnectionAttempt {
        let fileDescriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fileDescriptor >= 0 else {
            throw LoopAutomationError(.unavailable, message: "Couldn’t create a socket: \(LoopSocketIO.errnoDescription())")
        }

        let attempt = LoopSocketPath.withSocketAddress { address, length -> ConnectionAttempt in
            if connect(fileDescriptor, address, length) == 0 {
                return .connected(fileDescriptor)
            }
            return .failed(errno)
        }
        guard let attempt else {
            close(fileDescriptor)
            throw LoopAutomationError(.unavailable, message: "Loop’s socket path is too long: \(LoopSocketPath.path)")
        }
        if case .failed = attempt {
            close(fileDescriptor)
        }
        return attempt
    }

    private func connectToLoop(noLaunch: Bool) throws(LoopAutomationError) -> Int32 {
        // Starts before opening Loop, so a slow LaunchServices request counts toward the same limit
        let deadline = AutoStartPolicy.deadline(start: ProcessInfo.processInfo.systemUptime)

        switch try connectOnce() {
        case let .connected(descriptor):
            return descriptor
        case let .failed(code):
            switch AutoStartPolicy.action(errno: code, noLaunch: noLaunch, otherInstanceRunning: LoopLauncher.otherRunningInstance() != nil) {
            case .fail:
                throw Self.connectionError(errno: code)
            case .open:
                try LoopLauncher.open(inBackground: true, waitingAtMost: max(0, deadline - ProcessInfo.processInfo.systemUptime))
            case .wait:
                break
            }
        }

        while let delay = AutoStartPolicy.retryDelay(now: ProcessInfo.processInfo.systemUptime, deadline: deadline) {
            Thread.sleep(forTimeInterval: delay)
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            switch try connectOnce() {
            case let .connected(descriptor):
                return descriptor
            case let .failed(code):
                if code != ENOENT, code != ECONNREFUSED {
                    throw Self.connectionError(errno: code)
                }
            }
        }
        throw LoopAutomationError(.timeout, message: "Loop didn’t start in time")
    }

    private static func connectionError(errno code: Int32) -> LoopAutomationError {
        switch code {
        case ENOENT, ECONNREFUSED:
            // No socket at all also covers versions of Loop from before the command-line tool
            LoopAutomationError(.unavailable, message: "Couldn’t reach Loop. Run 'loop launch' to open it, and make sure it’s up to date.")
        default:
            LoopAutomationError(.unavailable, message: "Couldn’t connect to Loop at \(LoopSocketPath.path): \(LoopSocketIO.errnoDescription(code))")
        }
    }
}

struct CLIRequest {
    let url: URL

    init(route: LoopRoute, queryItems: [URLQueryItem] = []) {
        self.url = route.url(queryItems: queryItems)
    }
}

struct CLIResponse {
    let rawOutput: String
    let automationResponse: LoopAutomationResponse?

    init(rawOutput: String) {
        self.rawOutput = rawOutput
        self.automationResponse = try? LoopAutomationJSON.decodeResponse(from: rawOutput)
    }

    var isSuccess: Bool {
        automationResponse?.success == true
    }

    var result: LoopAutomationResult? {
        automationResponse?.result
    }

    var automationError: LoopAutomationError? {
        automationResponse?.error
    }
}
