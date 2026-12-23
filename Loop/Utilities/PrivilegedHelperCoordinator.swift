//
//  PrivilegedHelperCoordinator.swift
//  Loop
//
//  Created by Kai Azim on 2026-02-23.
//

import Foundation
import os
import Scribe
import Security
import ServiceManagement

/// Localized for alerts. The details are technical, so they're kept as they are for diagnosing problems.
private enum PrivilegedHelperCoordinatorError: LocalizedError {
    case authorizationFailed(details: String)
    case helperUnavailable(details: String)
    case helperFailed(details: String)
    /// The helper's own explanation, like a file that's in the way
    case helperReported(String)

    var errorDescription: String? {
        switch self {
        case let .authorizationFailed(details):
            String(localized: "Loop couldn’t get administrator authorization. (\(details))", comment: "Error shown when installing the command-line tool or an update fails because the administrator password prompt couldn’t be shown. %@ is a technical detail for troubleshooting.")
        case let .helperUnavailable(details):
            String(localized: "Loop’s helper is missing or damaged. Reinstall Loop, then try again. (\(details))", comment: "Error shown when installing the command-line tool or an update fails because Loop’s privileged helper couldn’t be found or started. %@ is a technical detail for troubleshooting.")
        case let .helperFailed(details):
            String(localized: "Loop’s helper stopped before it finished. (\(details))", comment: "Error shown when installing the command-line tool or an update fails because Loop’s privileged helper stopped partway through. %@ is a technical detail for troubleshooting.")
        case let .helperReported(message):
            message
        }
    }
}

@Loggable
final class PrivilegedHelperCoordinator {
    /// The user dismissed the administrator password prompt
    struct AuthorizationCanceled: LocalizedError {
        var errorDescription: String? {
            String(localized: "Administrator authorization was canceled.", comment: "Error shown when the administrator password prompt is canceled, such as the reason an update couldn’t be installed.")
        }
    }

    enum PrivilegedHelperReadiness {
        case available
        case unavailable(reason: String)
    }

    final class PrivilegedSession {
        private unowned let coordinator: PrivilegedHelperCoordinator
        private let connection: NSXPCConnection

        fileprivate init(coordinator: PrivilegedHelperCoordinator, connection: NSXPCConnection) {
            self.coordinator = coordinator
            self.connection = connection
        }

        /// Invokes the helper atomic swap using a rollback token instead of caller-provided paths.
        func atomicSwap(rollbackID: String) async throws {
            let operation = PrivilegedOperation.atomicSwap(rollbackID: rollbackID)
            try await coordinator.performXPCOperation(connection: connection, operation: operation)
        }

        /// Invokes helper restore for the rollback token selected by the caller.
        func restoreFromBackup(rollbackID: String) async throws {
            let operation = PrivilegedOperation.restore(rollbackID: rollbackID)
            try await coordinator.performXPCOperation(connection: connection, operation: operation)
        }

        /// Removes the authenticated client's current app bundle.
        func removeCurrentBundle() async throws {
            let operation = PrivilegedOperation.removeCurrentBundle
            try await coordinator.performXPCOperation(connection: connection, operation: operation)
        }

        func installCommandLineTool() async throws {
            let operation = PrivilegedOperation.installCommandLineTool
            try await coordinator.performXPCOperation(connection: connection, operation: operation)
        }

        func uninstallCommandLineTool() async throws {
            let operation = PrivilegedOperation.uninstallCommandLineTool
            try await coordinator.performXPCOperation(connection: connection, operation: operation)
        }
    }

    private final class ContinuationCompletion: Sendable {
        private struct State {
            var didComplete = false
            var timeoutTask: Task<(), Never>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        /// Returns true only for the first caller, and cancels the timeout.
        func tryComplete() -> Bool {
            let (isFirst, timeoutTask) = state.withLock { state -> (Bool, Task<(), Never>?) in
                guard !state.didComplete else { return (false, nil) }
                state.didComplete = true
                defer { state.timeoutTask = nil }
                return (true, state.timeoutTask)
            }

            timeoutTask?.cancel()
            return isFirst
        }

        func setTimeoutTask(_ task: Task<(), Never>) {
            let didComplete = state.withLock { state in
                if !state.didComplete {
                    state.timeoutTask = task
                }
                return state.didComplete
            }

            if didComplete {
                task.cancel()
            }
        }
    }

    private let fileManager: FileManager

    private let operationTimeout: Duration = .seconds(90)

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    func privilegedHelperReadiness() -> PrivilegedHelperReadiness {
        do {
            _ = try helperExecutableURL()
            return .available
        } catch {
            return .unavailable(reason: error.localizedDescription)
        }
    }

    func withPrivilegedSession<T>(
        prompt: String,
        _ body: (PrivilegedSession) async throws -> T
    ) async throws -> T {
        let helperURL = try helperExecutableURL()

        var authRef: AuthorizationRef?
        let createStatus = AuthorizationCreate(nil, nil, [], &authRef)

        guard createStatus == errAuthorizationSuccess, let authRef else {
            throw PrivilegedHelperCoordinatorError.authorizationFailed(details: authorizationErrorMessage(for: createStatus))
        }

        defer {
            AuthorizationFree(authRef, [.destroyRights])
        }

        try requestPrivilegedHelperAuthorizationRight(authRef, prompt: prompt)

        let serviceName = PrivilegedHelperConstants.serviceName
        let jobDictionary = makeJobDictionary(serviceName: serviceName, helperPath: helperURL.path)

        try submit(jobDictionary, authRef: authRef)
        defer {
            removeSubmittedJob(serviceName: serviceName, authRef: authRef)
        }

        // Give launchd a brief moment to bootstrap the helper listener.
        try await Task.sleep(for: .milliseconds(250))

        let connection = NSXPCConnection(machServiceName: serviceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: PrivilegedHelperProtocol.self)
        connection.resume()

        defer {
            connection.invalidationHandler = nil
            connection.interruptionHandler = nil
            connection.invalidate()
        }

        let session = PrivilegedSession(coordinator: self, connection: connection)
        return try await body(session)
    }

    private func performXPCOperation(connection: NSXPCConnection, operation: PrivilegedOperation) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let completion = ContinuationCompletion()

            // Keep completion synchronous so competing callbacks cannot resume more than once.
            let finish: (Result<(), Error>) -> () = { result in
                guard completion.tryComplete() else { return }
                connection.interruptionHandler = nil
                connection.invalidationHandler = nil
                switch result {
                case .success:
                    continuation.resume(returning: ())
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }

            connection.interruptionHandler = {
                self.log.warn("Privileged helper \(operation.name) interrupted during shared session")
                finish(.failure(PrivilegedHelperCoordinatorError.helperFailed(details: "\(operation.name) interrupted")))
            }
            connection.invalidationHandler = {
                self.log.warn("Privileged helper \(operation.name) invalidated during shared session")
                finish(.failure(PrivilegedHelperCoordinatorError.helperFailed(details: "\(operation.name) invalidated")))
            }

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                self.log.warn("Privileged helper \(operation.name) transport failed during shared session: \(error.localizedDescription)")
                finish(.failure(PrivilegedHelperCoordinatorError.helperFailed(details: "\(operation.name) transport failed: \(error.localizedDescription)")))
            }) as? PrivilegedHelperProtocol else {
                self.log.warn("Failed to connect to privileged helper for \(operation.name)")
                finish(.failure(PrivilegedHelperCoordinatorError.helperFailed(details: "couldn’t connect")))
                return
            }

            // Set up before invoking, since the reply can arrive first
            completion.setTimeoutTask(Task {
                do {
                    try await Task.sleep(for: self.operationTimeout)
                } catch {
                    return
                }

                self.log.warn("Privileged helper \(operation.name) timed out during shared session")
                finish(.failure(PrivilegedHelperCoordinatorError.helperFailed(details: "\(operation.name) timed out")))
            })

            // NSXPC reports remote failures via callbacks; direct throwing proxy calls can raise uncaught Objective-C exceptions.
            operation.invoke(on: proxy) { error in
                if let error {
                    finish(.failure(PrivilegedHelperCoordinatorError.helperReported(error.localizedDescription)))
                } else {
                    finish(.success(()))
                }
            }
        }
    }

    private func helperExecutableURL() throws -> URL {
        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchServices", isDirectory: true)
            .appendingPathComponent(PrivilegedHelperConstants.helperExecutableName, isDirectory: false)

        let canonicalHelperURL = helperURL.resolvingSymlinksInPath().standardizedFileURL
        let helperPath = canonicalHelperURL.path

        guard fileManager.fileExists(atPath: helperPath) else {
            throw PrivilegedHelperCoordinatorError.helperUnavailable(details: "not found at \(helperPath)")
        }

        guard fileManager.isExecutableFile(atPath: helperPath) else {
            throw PrivilegedHelperCoordinatorError.helperUnavailable(details: "not executable at \(helperPath)")
        }

        return canonicalHelperURL
    }

    private func requestPrivilegedHelperAuthorizationRight(_ authRef: AuthorizationRef, prompt: String) throws {
        let rightName = privilegedHelperAuthorizationRightName()

        let getStatus = rightName.withCString { AuthorizationRightGet($0, nil) }
        if getStatus == errAuthorizationDenied {
            let setStatus = rightName.withCString { rightNameCString in
                // Mirrors Sparkle's code. If kSMRightModifySystemDaemons is added,
                // the permission prompt changes, seems to change the wording.
                AuthorizationRightSet(
                    authRef,
                    rightNameCString,
                    kAuthorizationRuleAuthenticateAsAdmin as CFTypeRef,
                    nil,
                    nil,
                    nil
                )
            }

            if setStatus != errAuthorizationSuccess {
                log.warn("Failed to set privileged helper authorization right \(rightName): \(authorizationErrorMessage(for: setStatus))")
            }
        } else if getStatus != errAuthorizationSuccess {
            log.warn("Failed to retrieve privileged helper authorization right \(rightName): \(authorizationErrorMessage(for: getStatus))")
        }

        // The right has no stored description, so this prompt is the only text shown
        let rightsStatus: OSStatus = rightName.withCString { rightNameCString in
            kAuthorizationEnvironmentPrompt.withCString { promptKeyCString in
                prompt.withCString { promptCString in
                    var requestedRight = AuthorizationItem(
                        name: rightNameCString,
                        valueLength: 0,
                        value: nil,
                        flags: 0
                    )
                    var promptItem = AuthorizationItem(
                        name: promptKeyCString,
                        valueLength: strlen(promptCString),
                        value: UnsafeMutableRawPointer(mutating: promptCString),
                        flags: 0
                    )

                    return withUnsafeMutablePointer(to: &requestedRight) { rightPtr in
                        withUnsafeMutablePointer(to: &promptItem) { promptPtr in
                            var requestedRights = AuthorizationRights(count: 1, items: rightPtr)
                            var environment = AuthorizationEnvironment(count: 1, items: promptPtr)
                            return AuthorizationCopyRights(
                                authRef,
                                &requestedRights,
                                &environment,
                                [.interactionAllowed, .extendRights],
                                nil
                            )
                        }
                    }
                }
            }
        }

        guard rightsStatus == errAuthorizationSuccess else {
            if rightsStatus == errAuthorizationCanceled {
                throw AuthorizationCanceled()
            }

            throw PrivilegedHelperCoordinatorError.authorizationFailed(details: authorizationErrorMessage(for: rightsStatus))
        }

        log.info("Authorization rights granted for one-shot privileged helper")
    }

    private func privilegedHelperAuthorizationRightName() -> String {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.MrKai77.Loop"
        return "\(bundleIdentifier).privileged-helper-authorization"
    }

    private func makeJobDictionary(serviceName: String, helperPath: String) -> [String: Any] {
        [
            "Label": serviceName,
            "ProgramArguments": [
                helperPath
            ],
            "MachServices": [
                serviceName: true
            ],
            "RunAtLoad": true,
            "LaunchOnlyOnce": true
        ]
    }

    private func submit(_ jobDictionary: [String: Any], authRef: AuthorizationRef) throws {
        var error: Unmanaged<CFError>?
        let success = SMJobSubmit(
            kSMDomainSystemLaunchd,
            jobDictionary as CFDictionary,
            authRef,
            &error
        )

        guard success else {
            let details = error?.takeRetainedValue().localizedDescription ?? "Unknown privileged submission failure"
            throw PrivilegedHelperCoordinatorError.helperUnavailable(details: "submission failed: \(details)")
        }
    }

    private func removeSubmittedJob(serviceName: String, authRef: AuthorizationRef) {
        var error: Unmanaged<CFError>?
        let removed = SMJobRemove(
            kSMDomainSystemLaunchd,
            serviceName as CFString,
            authRef,
            true,
            &error
        )

        guard !removed else {
            return
        }

        let details = error?.takeRetainedValue().localizedDescription ?? "Unknown cleanup failure"
        log.warn("Failed to remove privileged helper job \(serviceName): \(details)")
    }

    private func authorizationErrorMessage(for status: OSStatus) -> String {
        if status == errAuthorizationCanceled {
            return "User canceled administrator authorization (OSStatus \(status))"
        }

        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "\(message) (OSStatus \(status))"
        }

        return "OSStatus \(status)"
    }
}

private enum PrivilegedOperation {
    case atomicSwap(rollbackID: String)
    case restore(rollbackID: String)
    case removeCurrentBundle
    case installCommandLineTool
    case uninstallCommandLineTool

    var name: String {
        switch self {
        case .atomicSwap:
            "atomic swap"
        case .restore:
            "restore"
        case .removeCurrentBundle:
            "remove current bundle"
        case .installCommandLineTool:
            "install command-line tool"
        case .uninstallCommandLineTool:
            "uninstall command-line tool"
        }
    }

    /// Dispatches the selected privileged operation on the typed helper proxy.
    func invoke(on proxy: PrivilegedHelperProtocol, reply: @escaping (NSError?) -> ()) {
        switch self {
        case let .atomicSwap(rollbackID):
            proxy.atomicSwap(rollbackID: rollbackID, withReply: reply)
        case let .restore(rollbackID):
            proxy.restoreFromBackup(rollbackID: rollbackID, withReply: reply)
        case .removeCurrentBundle:
            proxy.removeCurrentBundle(withReply: reply)
        case .installCommandLineTool:
            proxy.installCommandLineTool(withReply: reply)
        case .uninstallCommandLineTool:
            proxy.uninstallCommandLineTool(withReply: reply)
        }
    }
}
