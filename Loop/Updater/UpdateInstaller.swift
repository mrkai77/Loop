//
//  UpdateInstaller.swift
//  Loop
//
//  Created by Kami on 2026-01-22.
//

import AppKit
import Foundation
import os
import Scribe
import Security

@Loggable
actor UpdateInstaller {
    enum InstallationPermissionState {
        case writable
        case needsElevation(reason: String)
        case notWritableNoElevationPossible(reason: String)
    }

    // MARK: - Properties

    private let backupManager: BackupManager
    private let fileManager: FileManager
    private let privilegedHelperCoordinator: PrivilegedHelperCoordinator

    private var relocateToApplications = false
    private var installedAppURL: URL = Bundle.main.bundleURL
    private var installationPermissionState: InstallationPermissionState = .writable

    private var userHomeDirectory: URL {
        LoopSupportPaths.canonical(fileManager.homeDirectoryForCurrentUser)
    }

    private var stagingRootDirectory: URL {
        LoopSupportPaths.stagingDirectory(homeDirectory: userHomeDirectory)
    }

    private var rollbackRootDirectory: URL {
        LoopSupportPaths.rollbackDirectory(homeDirectory: userHomeDirectory)
    }

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.backupManager = BackupManager(fileManager: fileManager)
        self.privilegedHelperCoordinator = PrivilegedHelperCoordinator()
    }

    func installUpdate(
        from downloadURL: URL,
        manifest: UpdateManifest,
        progress: @escaping @MainActor @Sendable (UpdateProgress) -> ()
    ) async throws {
        log.info("Starting installation of update: \(manifest.version)")

        // Step 1: Verify download integrity
        try await verifyDownloadIntegrity(downloadURL, manifest: manifest)
        await progress(UpdateProgress(phase: .downloading, percentage: 1.0 / 7.0))

        // Step 2: Extract and verify
        let extractedURL = try await extract(downloadURL)
        await progress(UpdateProgress(phase: .extracting, percentage: 2.0 / 7.0))

        // Step 3: Verify extraction integrity
        try await verifyExtractionIntegrity(extractedURL, manifest: manifest)
        await progress(UpdateProgress(phase: .verifying, percentage: 3.0 / 7.0))

        // Step 4: Perform safe installation
        try await performSafeInstallation(from: extractedURL, manifest: manifest)
        await progress(UpdateProgress(phase: .installing, percentage: 4.0 / 7.0))

        // Step 5: Comprehensive verification
        try await performFinalVerification(manifest: manifest)
        await progress(UpdateProgress(phase: .verifying, percentage: 5.0 / 7.0))

        // Step 6: Cleanup
        try await performSafeCleanup(extractedURL, downloadURL)
        await progress(UpdateProgress(phase: .cleaning, percentage: 6.0 / 7.0))

        try performPreRestartSafetyChecks()
        await progress(UpdateProgress(phase: .verifying, percentage: 7.0 / 7.0))

        log.success("Installation completed successfully")
    }

    func restartApplication() async {
        log.info("Preparing application restart from: \(installedAppURL.path)")

        // Verify the app exists before attempting restart
        guard fileManager.fileExists(atPath: installedAppURL.path) else {
            log.error("Application not found at path before restart: \(installedAppURL.path)")
            return
        }

        log.notice("Application will now restart. New instance will launch in 0.5 seconds.")

        let appURL = installedAppURL
        let process = Process()
        process.launchPath = "/bin/sh"
        process.arguments = ["-c", "sleep 0.5; open \"\(appURL.path)\""]
        process.launch()

        await MainActor.run {
            NSApp.terminate(nil)
        }
    }

    // MARK: - Pre-Installation Safety Checks

    private func performPreInstallationChecks(manifest: UpdateManifest) async throws {
        log.info("Performing pre-installation safety checks")

        try Task.checkCancellation()

        let checks: [(String, () async throws -> ())] = [
            ("disk space", { try await self.verifyDiskSpace(manifest: manifest) }),
            ("current app integrity", { try await self.verifyCurrentAppIntegrity() }),
            ("installation permissions", { try await self.verifyInstallationPermissions() }),
            ("conflicting processes", { try await self.checkForConflictingRunningProcesses() })
        ]

        for (checkName, check) in checks {
            do {
                try await check()
                log.debug("\(checkName) check passed")
            } catch {
                log.error("\(checkName) check failed: \(error)")
                throw error
            }
        }

        log.success("All pre-installation safety checks passed")
    }

    /// Runs the checks that don't need the download, then asks where to install; returns false when the user cancels.
    func prepareInstall(manifest: UpdateManifest) async throws -> Bool {
        try await performPreInstallationChecks(manifest: manifest)
        return await prepareInstallLocation()
    }

    private func prepareInstallLocation() async -> Bool {
        let location = AppLocation.current

        switch location {
        case .systemApplications, .userApplications:
            log.info("App is in Applications folder: \(location)")
            relocateToApplications = false
        case .translocated, .readOnlyVolume:
            log.warn("App can't be updated in place: \(location)")

            guard await askUserForRequiredRelocation(location) else {
                log.info("User cancelled the update instead of moving to the Applications folder")
                return false
            }

            log.info("User chose to install to Applications folder")
            relocateToApplications = true
        case let .other(path):
            log.warn("App is not in Applications folder: \(path)")

            switch await askUserForRelocation() {
            case .install:
                log.info("User chose to install to Applications folder")
                relocateToApplications = true
            case .keep:
                log.info("User chose to keep current location. Update will install to: \(path)")
                relocateToApplications = false
            case .cancel:
                log.info("User cancelled the update from the relocation prompt")
                return false
            }
        }

        return true
    }

    private enum RelocationChoice {
        case install, keep, cancel
    }

    @MainActor
    private func askUserForRelocation() async -> RelocationChoice {
        let alert = NSAlert()
        alert.messageText = String(localized: "Move to Applications Folder?")
        alert.informativeText = String(localized: "\(Bundle.main.appName) isn’t in your Applications folder. Would you like to install the update to your Applications folder instead?")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Install in Applications Folder"))
        alert.addButton(withTitle: String(localized: "Keep in Current Location"))
        alert.addButton(withTitle: String(localized: "Cancel Update"))

        switch alert.runModal() {
        case .alertFirstButtonReturn: return .install
        case .alertSecondButtonReturn: return .keep
        default: return .cancel
        }
    }

    @MainActor
    private func askUserForRequiredRelocation(_ location: AppLocation) async -> Bool {
        let appName = Bundle.main.appName
        let alert = NSAlert()
        alert.messageText = String(localized: "\(appName) Can’t Be Updated Here", comment: "Alert title when the app runs from a location it can't update. %@ is the app’s name.")
        alert.informativeText = if case .translocated = location {
            String(localized: "\(appName) is running from the location it was downloaded to, so it can’t be updated there. The update will be installed in your Applications folder instead.", comment: "Alert text when macOS runs the app from a temporary copy of where it was downloaded. %@ is the app’s name.")
        } else {
            String(localized: "\(appName) is running from a disk image or another location that can’t be changed, so it can’t be updated there. The update will be installed in your Applications folder instead.", comment: "Alert text when the app runs from a disk image or other read-only location. %@ is the app’s name.")
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "Install in Applications Folder"))
        alert.addButton(withTitle: String(localized: "Cancel Update"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func verifyDiskSpace(manifest: UpdateManifest) async throws {
        log.info("Verifying disk space requirements")

        let currentAppSize = try fileManager.calculateDirectorySize(Bundle.main.bundleURL)
        let requiredSpace = currentAppSize * 3 + manifest.size // Current app + backup + new app, plus the download

        let availableSpace = try getAvailableDiskSpace()

        guard availableSpace > requiredSpace else {
            let errorMessage =
                "Insufficient disk space. Required: \(requiredSpace.formattedBytes), Available: \(availableSpace.formattedBytes)"
            log.error("\(errorMessage)")
            throw UpdateError.installationFailed(errorMessage)
        }

        log.success("Disk space verification passed. Available: \(availableSpace.formattedBytes), Required: \(requiredSpace.formattedBytes)")
    }

    private func verifyCurrentAppIntegrity() async throws {
        try validateAppBundle(Bundle.main.bundleURL, skipVersionCheck: true)
        log.success("Current application integrity verified")
    }

    private func verifyInstallationPermissions() async throws {
        log.info("Verifying installation permissions")

        let currentAppURL = Bundle.main.bundleURL
        let parentDirectory = currentAppURL.deletingLastPathComponent()

        guard fileManager.isWritableFile(atPath: parentDirectory.path) else {
            installationPermissionState = permissionStateForRestrictedInstallLocation(
                baseReason: "No write permissions to application directory: \(parentDirectory.path)"
            )
            return
        }

        // Moving the bundle aside needs write access to the bundle itself, not just its folder.
        guard fileManager.isWritableFile(atPath: currentAppURL.path) else {
            installationPermissionState = permissionStateForRestrictedInstallLocation(
                baseReason: "No write permissions to application bundle: \(currentAppURL.path)"
            )
            return
        }

        let testFile = parentDirectory.appendingPathComponent("loop_permission_test_\(UUID().uuidString)")

        do {
            try "test".write(to: testFile, atomically: true, encoding: .utf8)
            try fileManager.removeItem(at: testFile)
            installationPermissionState = .writable
            log.success("Installation permissions verified")
        } catch {
            try? fileManager.removeItem(at: testFile)

            guard isExplicitPermissionError(error) else {
                throw UpdateError.installationFailed("Cannot verify installation permissions: \(error.localizedDescription)")
            }

            installationPermissionState = permissionStateForRestrictedInstallLocation(
                baseReason: "Cannot write to application directory: \(error.localizedDescription)"
            )
        }
    }

    private func permissionStateForRestrictedInstallLocation(baseReason: String) -> InstallationPermissionState {
        switch privilegedHelperCoordinator.privilegedHelperReadiness() {
        case .available:
            .needsElevation(reason: baseReason)
        case let .unavailable(helperReason):
            .notWritableNoElevationPossible(reason: "\(baseReason). \(helperReason)")
        }
    }

    private func isExplicitPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError

        if nsError.domain == NSCocoaErrorDomain {
            let cocoaPermissionCodes: Set<Int> = [
                NSFileReadNoPermissionError,
                NSFileWriteNoPermissionError,
                NSFileWriteVolumeReadOnlyError
            ]
            return cocoaPermissionCodes.contains(nsError.code)
        }

        if nsError.domain == NSPOSIXErrorDomain,
           let code = POSIXErrorCode(rawValue: Int32(nsError.code)) {
            return code == .EACCES || code == .EPERM || code == .EROFS
        }

        return false
    }

    private func checkForConflictingRunningProcesses() async throws {
        log.info("Checking for interfering processes")

        // Check if any other updater processes are running
        let runningApps = NSWorkspace.shared.runningApplications
        let interferingApps = runningApps.filter { app in
            guard let bundleId = app.bundleIdentifier else { return false }
            return bundleId.contains("updater") || bundleId.contains("installer")
        }

        if !interferingApps.isEmpty {
            let appNames = interferingApps.compactMap(\.localizedName).joined(separator: ", ")
            log.warn("Found potentially interfering processes: \(appNames)")
        }

        log.success("Process interference check completed")
    }

    // MARK: - Download Verification

    private func verifyDownloadIntegrity(_ downloadURL: URL, manifest: UpdateManifest) async throws {
        try Task.checkCancellation()
        log.info("Performing comprehensive download verification")

        // Basic file existence and readability
        guard fileManager.fileExists(atPath: downloadURL.path) else {
            throw UpdateError.installationFailed("Download file does not exist: \(downloadURL.path)")
        }

        guard fileManager.isReadableFile(atPath: downloadURL.path) else {
            throw UpdateError.installationFailed("Download file is not readable: \(downloadURL.path)")
        }

        // File size verification
        let attributes = try fileManager.attributesOfItem(atPath: downloadURL.path)
        let fileSize = attributes[.size] as? Int64 ?? 0

        guard fileSize > 0 else {
            throw UpdateError.installationFailed("Download file is empty")
        }

        // Minimum reasonable size check (1KB)
        guard fileSize > 1024 else {
            throw UpdateError.installationFailed("Download file is suspiciously small: \(fileSize) bytes")
        }

        log.info("Download file size: \(fileSize.formattedBytes)")

        // Checksum verification
        try await ChecksumVerifier.verifyFile(
            downloadURL,
            expectedChecksum: manifest.checksums.zip
        )

        log.success("Download integrity verification completed")
    }

    // MARK: - Extraction

    private func extract(_ downloadURL: URL) async throws -> URL {
        try Task.checkCancellation()
        return try ZipExtractor.extract(from: downloadURL)
    }

    // MARK: - Extraction Integrity Verification

    private func verifyExtractionIntegrity(_ extractedURL: URL, manifest: UpdateManifest) async throws {
        try Task.checkCancellation()
        log.info("Performing extraction integrity verification")

        // Find and verify app bundle
        let appBundle = try BundleUtilities.findAppBundle(in: extractedURL)

        // Comprehensive bundle validation
        try validateAppBundle(appBundle, manifest: manifest)

        // Code signature validation
        try await validateAppCodeSignature(appBundle)

        log.success("Extraction integrity verification completed")
    }

    private func validateAppBundle(_ appBundle: URL, skipVersionCheck: Bool = false, manifest: UpdateManifest? = nil) throws {
        log.info("Validating app bundle: \(appBundle.lastPathComponent)")

        // Check bundle structure
        try BundleUtilities.verifyBundleStructure(appBundle)

        // Check Info.plist
        guard let plist = BundleUtilities.infoDictionary(of: appBundle) else {
            throw UpdateError.installationFailed("Could not read Info.plist")
        }

        guard BundleUtilities.isSameApp(at: appBundle, bundleIdentifier: Bundle.main.bundleIdentifier) else {
            throw UpdateError.installationFailed("\(appBundle.lastPathComponent) isn’t a copy of \(Bundle.main.appName)")
        }

        // Validate executable
        guard let executableName = plist["CFBundleExecutable"] as? String, !executableName.isEmpty else {
            throw UpdateError.installationFailed("Missing CFBundleExecutable")
        }

        let executablePath = appBundle.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard fileManager.fileExists(atPath: executablePath.path) else {
            throw UpdateError.installationFailed("Executable not found: \(executableName)")
        }

        let executableAttributes = try fileManager.attributesOfItem(atPath: executablePath.path)
        guard let permissions = executableAttributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o111 != 0 else {
            throw UpdateError.installationFailed("Executable lacks execute permissions")
        }

        // Version validation for extracted apps
        if !skipVersionCheck, let manifest {
            try BundleUtilities.verifyVersionMatches(bundleURL: appBundle, manifest: manifest)
        }

        // System compatibility check
        try validateSystemCompatibility(plist)

        log.success("App bundle validation completed")
    }

    private func validateSystemCompatibility(_ plist: NSDictionary) throws {
        // Check minimum OS version from plist
        if let minOSString = plist["LSMinimumSystemVersion"] as? String {
            let components = minOSString.split(separator: ".").compactMap { Int($0) }
            if components.count >= 2 {
                let minOSVersion = OperatingSystemVersion(
                    majorVersion: components[0],
                    minorVersion: components[1],
                    patchVersion: components.count > 2 ? components[2] : 0
                )

                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(minOSVersion) else {
                    throw UpdateError.installationFailed("App manifest inconsistency: app actually requires macOS \(minOSString) or later.")
                }
            }
        }

        // Check supported architectures – plist value is an array of strings
        if let archStrings = plist["LSArchitecturePriority"] as? [String] {
            // Map string representations to our internal Architecture enum
            let supportedArchitectures: [SystemInfo.Architecture] = archStrings.compactMap { arch in
                switch arch.lowercased() {
                case "arm64": .arm64
                case "x86_64", "x86-64", "x86": .x86_64
                default: nil
                }
            }

            guard !supportedArchitectures.isEmpty else {
                // No recognized architectures, assume compatible
                return
            }

            guard supportedArchitectures.contains(SystemInfo.architecture) else {
                throw UpdateError.installationFailed("App does not support current architecture")
            }
        }
    }

    private func validateAppCodeSignature(_ appBundle: URL) async throws {
        log.info("Validating app code signature")

        let creationFlags = SecCSFlags()
        let validationFlags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)

        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appBundle as CFURL, creationFlags, &staticCode)
        guard createStatus == errSecSuccess, let staticCode else {
            let message = securityErrorMessage(for: createStatus)
            throw UpdateError.installationFailed("Code signature object creation failed: \(message)")
        }

        let requirement: SecRequirement?
        do {
            requirement = try CodeSigningIdentity.sameTeamRequirement()
        } catch {
            throw UpdateError.installationFailed("Couldn't create the code signing requirement: \(error.localizedDescription)")
        }

        if requirement == nil {
            log.warn("\(Bundle.main.appName) has no team ID, so the update's signer isn't checked")
        }

        let validationStatus = SecStaticCodeCheckValidity(staticCode, validationFlags, requirement)
        guard validationStatus == errSecSuccess else {
            if validationStatus == errSecCSReqFailed {
                throw UpdateError.installationFailed("\(appBundle.lastPathComponent) isn't signed by \(Bundle.main.appName)'s developer")
            }
            let message = securityErrorMessage(for: validationStatus)
            throw UpdateError.installationFailed("Code signature validation failed: \(message)")
        }

        log.success("Code signature validation passed")
    }

    private func securityErrorMessage(for status: OSStatus) -> String {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "\(message) (OSStatus \(status))"
        }
        return "OSStatus \(status)"
    }

    // MARK: - Safe Installation

    private func performSafeInstallation(from extractedURL: URL, manifest: UpdateManifest) async throws {
        try Task.checkCancellation()
        log.info("Performing safe installation")

        let appBundle = try BundleUtilities.findAppBundle(in: extractedURL)

        if relocateToApplications {
            try await performRelocationInstall(from: appBundle, manifest: manifest)
        } else {
            // Pre-installation verification (checks current running app)
            try await verifyPreInstallationState()

            // Permissions were checked before the download, so check again in case they changed since
            try await verifyInstallationPermissions()

            // Perform atomic installation to current location
            let currentAppURL = Bundle.main.bundleURL

            switch installationPermissionState {
            case .writable:
                try await performAtomicInstallationNonPrivileged(from: appBundle, to: currentAppURL, manifest: manifest)
            case .needsElevation:
                log.info("Requesting administrator authorization for privileged installation")
                var enteredPrivilegedSession = false
                do {
                    try await privilegedHelperCoordinator.withPrivilegedSession(
                        prompt: String(localized: "\(Bundle.main.appName) is trying to install an update.", comment: "Administrator password prompt shown before installing an update. %@ is the app’s name.")
                    ) { session in
                        enteredPrivilegedSession = true
                        log.success("Administrator authorization granted; privileged session established")

                        do {
                            try await performAtomicInstallationPrivilegedWithSession(
                                from: appBundle,
                                to: currentAppURL,
                                manifest: manifest,
                                session: session
                            )
                        } catch {
                            if await askUserForApplicationsFallback(
                                failedTargetPath: currentAppURL.path,
                                after: error.localizedDescription
                            ) {
                                try await performRelocationInstall(
                                    from: appBundle,
                                    manifest: manifest,
                                    cleanupSession: session
                                )
                            } else {
                                throw UpdateError.installationFailed("Update requires administrator authorization to modify \(currentAppURL.path).")
                            }
                        }
                    }
                } catch {
                    // Without a session, offer the Applications folder instead, including when the password prompt was canceled.
                    // That's `AuthorizationCanceled`. A `CancellationError` means the update task itself was cancelled, so it's passed on.
                    guard !enteredPrivilegedSession, !(error is CancellationError) else {
                        throw error
                    }

                    if await askUserForApplicationsFallback(
                        failedTargetPath: currentAppURL.path,
                        after: error.localizedDescription
                    ) {
                        try await performRelocationInstall(from: appBundle, manifest: manifest)
                    } else {
                        throw UpdateError.installationFailed("Update requires administrator authorization to modify \(currentAppURL.path).")
                    }
                }
            case let .notWritableNoElevationPossible(reason):
                if await askUserForApplicationsFallback(
                    failedTargetPath: currentAppURL.path,
                    after: reason
                ) {
                    try await performRelocationInstall(from: appBundle, manifest: manifest)
                } else {
                    throw UpdateError.installationFailed("Cannot modify current application location: \(reason)")
                }
            }
        }

        // Post-installation verification
        try await verifyPostInstallationState(manifest: manifest)
        await runGatekeeperScan(on: installedAppURL)

        log.success("Safe installation completed")
    }

    /// Runs Gatekeeper's check now, like Sparkle, so the relaunch doesn't show "Verifying…". Failures are only logged.
    private func runGatekeeperScan(on appURL: URL) async {
        // gktool is unreliable before macOS 14.4: https://github.com/sparkle-project/Sparkle/issues/2491
        guard #available(macOS 14.4, *) else { return }

        let gktoolURL = URL(fileURLWithPath: "/usr/bin/gktool")
        guard fileManager.isExecutableFile(atPath: gktoolURL.path) else { return }

        let process = Process()
        process.executableURL = gktoolURL
        process.arguments = ["scan", appURL.path]

        var timeout: Task<(), Never>?
        defer { timeout?.cancel() }

        let status: Int32? = await withCheckedContinuation { continuation in
            // Resumes once, whether gktool exits or the timeout gives up on it
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Int32?) -> () = { status in
                let isFirst = resumed.withLock { resumed in
                    defer { resumed = true }
                    return !resumed
                }
                if isFirst { continuation.resume(returning: status) }
            }

            process.terminationHandler = { finish($0.terminationStatus) }
            do {
                try process.run()
            } catch {
                log.warn("Couldn't run gktool: \(error.localizedDescription)")
                finish(nil)
                return
            }

            timeout = Task {
                guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
                log.warn("Gatekeeper scan took too long; not waiting for it")
                process.terminate()
                finish(nil)
            }
        }

        if let status, status != 0 {
            log.warn("gktool exited with status \(status)")
        }
    }

    private func performRelocationInstall(
        from appBundle: URL,
        manifest: UpdateManifest,
        cleanupSession: PrivilegedHelperCoordinator.PrivilegedSession? = nil
    ) async throws {
        log.info("Installing to Applications folder")

        let sourceAppURL = relocationCleanupSource()
        let destinationURL = try relocationDestination()

        // Reuse the same staging + swap path used for regular updates so only swap
        // operations touch locations outside Loop's support directory.
        try await performAtomicInstallationNonPrivileged(
            from: appBundle,
            to: destinationURL,
            manifest: manifest
        )

        // Verify the installation
        try BundleUtilities.verifyBundleStructure(destinationURL)
        try BundleUtilities.verifyVersionMatches(bundleURL: destinationURL, manifest: manifest)

        // Store the new location for restart
        installedAppURL = destinationURL

        await cleanupOldRelocatedCopyIfNeeded(
            source: sourceAppURL,
            destination: destinationURL,
            cleanupSession: cleanupSession
        )

        log.success("Successfully installed to Applications folder")
    }

    private func relocationCleanupSource() -> URL? {
        switch AppLocation.current {
        // There's no public API to find a translocated app's original copy, so like a read-only volume, it's left in place
        case .translocated, .readOnlyVolume:
            log.info("App is translocated or on a read-only volume; its copy won't be moved to the Trash")
            return nil
        case .systemApplications, .userApplications, .other:
            return LoopSupportPaths.canonical(Bundle.main.bundleURL)
        }
    }

    private func relocationDestination() throws -> URL {
        let systemAppsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let systemDestinationURL = systemAppsURL.appendingPathComponent("Loop.app", isDirectory: true)

        if canReplace(systemDestinationURL), canWrite(to: systemAppsURL) {
            log.info("Relocating to /Applications")
            return LoopSupportPaths.canonical(systemDestinationURL)
        }

        let userAppsURL = LoopSupportPaths.canonical(
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        )
        let userDestinationURL = userAppsURL.appendingPathComponent("Loop.app", isDirectory: true)

        guard canReplace(userDestinationURL) else {
            throw UpdateError.installationFailed("\(userDestinationURL.path) is another app or can't be replaced")
        }

        try fileManager.createDirectory(at: userAppsURL, withIntermediateDirectories: true)
        log.info("/Applications can't be used without elevation; relocating to \(userAppsURL.path)")
        return LoopSupportPaths.canonical(userDestinationURL)
    }

    private func canReplace(_ url: URL) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return true }
        return fileManager.isWritableFile(atPath: url.path)
            && BundleUtilities.isSameApp(at: url, bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    private func canWrite(to directory: URL) -> Bool {
        guard fileManager.isWritableFile(atPath: directory.path) else { return false }

        let testFile = directory.appendingPathComponent("loop_permission_test_\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: testFile) }

        do {
            try "test".write(to: testFile, atomically: false, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    private func cleanupOldRelocatedCopyIfNeeded(
        source sourceAppURL: URL?,
        destination destinationURL: URL,
        cleanupSession: PrivilegedHelperCoordinator.PrivilegedSession?
    ) async {
        guard let sourceAppURL else { return }

        let canonicalSource = LoopSupportPaths.canonical(sourceAppURL)
        let canonicalDestination = LoopSupportPaths.canonical(destinationURL)

        guard canonicalSource != canonicalDestination else {
            log.debug("Skipping relocation cleanup because source and destination are identical")
            return
        }

        guard fileManager.fileExists(atPath: canonicalSource.path) else {
            log.debug("Skipping relocation cleanup because source app copy no longer exists at \(canonicalSource.path)")
            return
        }

        guard BundleUtilities.isSameApp(at: canonicalSource, bundleIdentifier: Bundle.main.bundleIdentifier) else {
            log.warn("Skipping relocation cleanup because \(canonicalSource.path) isn't a copy of this app")
            return
        }

        do {
            try fileManager.trashItem(at: canonicalSource, resultingItemURL: nil)
            log.info("Moved previous app copy to Trash after relocation: \(canonicalSource.path)")
            return
        } catch {
            guard isExplicitPermissionError(error) else {
                log.warn("Failed to remove previous app copy after relocation at \(canonicalSource.path): \(error.localizedDescription)")
                return
            }

            guard let cleanupSession else {
                log.debug("No pre-existing privileged session available for relocation cleanup; previous app copy remains at \(canonicalSource.path)")
                return
            }

            log.info("Could not move previous app copy to Trash due to permissions; attempting privileged cleanup with existing session")
            do {
                try await cleanupSession.removeCurrentBundle()
                log.info("Privileged cleanup removed previous app copy after relocation")
            } catch {
                log.debug("Existing privileged session could not remove previous app copy: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func askUserForApplicationsFallback(
        failedTargetPath: String,
        after failureReason: String
    ) async -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Administrator Authorization Required")
        alert.informativeText = String(
            localized: "\(Bundle.main.appName) couldn’t install the update at \(failedTargetPath) (\(failureReason)). Would you like to install this update in your Applications folder instead?"
        )
        alert.alertStyle = .warning
        alert.addButton(
            withTitle: String(localized: "Install in Applications Folder")
        )
        alert.addButton(
            withTitle: String(localized: "Cancel Update")
        )

        return alert.runModal() == .alertFirstButtonReturn
    }

    private func verifyPreInstallationState() async throws {
        log.info("Verifying pre-installation state")

        let currentAppURL = Bundle.main.bundleURL
        guard fileManager.fileExists(atPath: currentAppURL.path) else {
            throw UpdateError.installationFailed("Current application no longer exists before installation")
        }

        try validateAppBundle(currentAppURL, skipVersionCheck: true)
        log.success("Pre-installation state verified")
    }

    private func verifyPostInstallationState(manifest: UpdateManifest) async throws {
        log.info("Verifying post-installation state")

        guard fileManager.fileExists(atPath: installedAppURL.path) else {
            throw UpdateError.installationFailed("Application missing after installation - CRITICAL ERROR")
        }

        try validateAppBundle(installedAppURL, manifest: manifest)
        log.success("Post-installation state verified")
    }

    // MARK: - Atomic Installation

    private func performAtomicInstallationNonPrivileged(
        from sourceURL: URL,
        to destinationURL: URL,
        manifest: UpdateManifest
    ) async throws {
        log.info("Performing atomic installation")

        let stagingURL = stagingRootDirectory
            .appendingPathComponent("\(destinationURL.lastPathComponent).staging", isDirectory: true)

        var swapAttempted = false
        do {
            try copyToStaging(from: sourceURL, to: stagingURL)
            try await verifyStaged(stagingURL, manifest: manifest)
            swapAttempted = true
            try await atomicSwap(staged: stagingURL, current: destinationURL)
            log.info("Atomic installation completed successfully")
        } catch {
            removeStagingCopy(at: stagingURL, manifest: manifest, swapAttempted: swapAttempted)
            throw error
        }
    }

    private func performAtomicInstallationPrivilegedWithSession(
        from sourceURL: URL,
        to destinationURL: URL,
        manifest: UpdateManifest,
        session: PrivilegedHelperCoordinator.PrivilegedSession
    ) async throws {
        let stagingURL = stagingRootDirectory
            .appendingPathComponent("\(destinationURL.lastPathComponent).staging", isDirectory: true)

        var swapAttempted = false
        do {
            try copyToStaging(from: sourceURL, to: stagingURL)
            log.info("Verifying staged application immediately before privileged swap")
            try await verifyStaged(stagingURL, manifest: manifest)
            swapAttempted = true
            try await atomicSwapPrivileged(
                staged: stagingURL,
                current: destinationURL,
                session: session
            )
            log.success("Privileged atomic installation completed successfully")
        } catch {
            removeStagingCopy(at: stagingURL, manifest: manifest, swapAttempted: swapAttempted)
            throw error
        }
    }

    /// Removes the staged update, unless a failed swap left the previous version there instead.
    private func removeStagingCopy(at stagingURL: URL, manifest: UpdateManifest, swapAttempted: Bool) {
        guard fileManager.fileExists(atPath: stagingURL.path) else { return }

        guard !swapAttempted || (try? BundleUtilities.verifyVersionMatches(bundleURL: stagingURL, manifest: manifest)) != nil else {
            log.warn("Staging holds the previous version after a failed swap; leaving it at \(stagingURL.path)")
            return
        }

        try? fileManager.removeItem(at: stagingURL)
    }

    private func copyToStaging(from sourceURL: URL, to stagingURL: URL) throws {
        try Task.checkCancellation()

        log.debug("Copying application to staging area")

        try fileManager.createDirectory(
            at: stagingURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        if fileManager.fileExists(atPath: stagingURL.path) {
            try fileManager.removeItem(at: stagingURL)
        }
        try fileManager.copyItem(at: sourceURL, to: stagingURL)
    }

    private func verifyStaged(_ stagingURL: URL, manifest: UpdateManifest) async throws {
        try Task.checkCancellation()

        log.debug("Verifying staged application")

        try BundleUtilities.verifyBundleStructure(stagingURL)
        try BundleUtilities.verifyVersionMatches(bundleURL: stagingURL, manifest: manifest)
        try await testStagedApplication(stagingURL)
    }

    private func testStagedApplication(_ bundleURL: URL) async throws {
        log.debug("Testing staged application")

        let executablePath = bundleURL.appendingPathComponent("Contents/MacOS")
        let contents = try fileManager.contentsOfDirectory(
            at: executablePath,
            includingPropertiesForKeys: nil
        )

        guard !contents.isEmpty else {
            log.error("No executable found in MacOS directory")
            throw UpdateError.installationFailed("No executable found in app bundle")
        }

        log.debug("Application testing passed")
    }

    private func atomicSwap(staged stagingURL: URL, current currentURL: URL) async throws {
        try Task.checkCancellation()

        log.info("Starting atomic swap")
        log.info("Current app: \(currentURL.path)")
        log.info("Staged app: \(stagingURL.path)")

        let rollbackID = try createTransientRollbackID()
        let rollbackContainerURL = rollbackRootDirectory.appendingPathComponent(rollbackID, isDirectory: true)
        let backupBundleURL = rollbackContainerURL.appendingPathComponent(
            currentURL.lastPathComponent,
            isDirectory: true
        )

        try await performSwapOperation(
            current: currentURL,
            staged: stagingURL,
            backupBundle: backupBundleURL
        )

        await archiveRollbackSnapshotIfPresent(at: rollbackContainerURL)
    }

    private func atomicSwapPrivileged(
        staged stagingURL: URL,
        current currentURL: URL,
        session: PrivilegedHelperCoordinator.PrivilegedSession
    ) async throws {
        try Task.checkCancellation()

        log.info("Starting privileged atomic swap")
        log.info("Current app: \(currentURL.path)")
        log.info("Staged app: \(stagingURL.path)")

        let rollbackID = try createTransientRollbackID()
        let rollbackContainerURL = rollbackRootDirectory.appendingPathComponent(rollbackID, isDirectory: true)
        let backupBundleURL = rollbackContainerURL.appendingPathComponent(
            currentURL.lastPathComponent,
            isDirectory: true
        )

        do {
            log.info("Invoking privileged helper atomic swap")
            try await session.atomicSwap(rollbackID: rollbackID)

            try verifyPrivilegedSwapCompletion(current: currentURL, backupBundle: backupBundleURL, staged: stagingURL)
        } catch {
            log.error("Privileged atomic swap failed: \(error.localizedDescription)")
            try await reconcilePrivilegedSwapFailure(
                current: currentURL,
                staged: stagingURL,
                rollbackID: rollbackID,
                originalError: error,
                session: session
            )
        }

        await archiveRollbackSnapshotIfPresent(at: rollbackContainerURL)
    }

    private func reconcilePrivilegedSwapFailure(
        current currentURL: URL,
        staged stagingURL: URL,
        rollbackID: String,
        originalError: Error,
        session: PrivilegedHelperCoordinator.PrivilegedSession
    ) async throws {
        let rollbackContainerURL = rollbackRootDirectory.appendingPathComponent(rollbackID, isDirectory: true)
        let backupBundleURL = rollbackContainerURL.appendingPathComponent(
            currentURL.lastPathComponent,
            isDirectory: true
        )
        let currentExists = fileManager.fileExists(atPath: currentURL.path)
        let backupExists = fileManager.fileExists(atPath: backupBundleURL.path)

        if currentExists, backupExists {
            do {
                try verifyPrivilegedSwapCompletion(current: currentURL, backupBundle: backupBundleURL, staged: stagingURL)
                log.notice("Privileged swap and ownership validation completed despite transport failure; continuing installation")
                return
            } catch {
                log.warn("Privileged swap state or ownership check failed after transport error; attempting recovery restore: \(error.localizedDescription)")
            }
        }

        guard backupExists else {
            guard currentExists else {
                throw UpdateError.installationFailed(
                    "Privileged atomic swap failed and no backup was available for recovery: \(originalError.localizedDescription)"
                )
            }

            do {
                try validateAppBundle(currentURL, skipVersionCheck: true)
                try verifyPrivilegedInstalledOwnership(current: currentURL)
            } catch {
                throw UpdateError.installationFailed(
                    "Privileged atomic swap failed, backup snapshot was unavailable, and restored app verification failed: \(originalError.localizedDescription). Verification error: \(error.localizedDescription)"
                )
            }

            throw UpdateError.installationFailed(
                "Privileged atomic swap failed. The previous app version was restored successfully."
            )
        }

        do {
            log.notice("Attempting privileged rollback recovery using the existing authorized session")
            try await session.restoreFromBackup(rollbackID: rollbackID)

            guard fileManager.fileExists(atPath: currentURL.path) else {
                throw UpdateError.installationFailed("Privileged restore failed: restored app not found at \(currentURL.path)")
            }

            try validateAppBundle(currentURL, skipVersionCheck: true)
        } catch {
            throw UpdateError.installationFailed(
                "Privileged atomic swap failed and restore was unsuccessful: \(originalError.localizedDescription). Recovery error: \(error.localizedDescription)"
            )
        }

        throw UpdateError.installationFailed(
            "Privileged atomic swap failed. The previous app version was restored successfully."
        )
    }

    private func performSwapOperation(current: URL, staged: URL, backupBundle: URL) async throws {
        let currentExists = fileManager.fileExists(atPath: current.path)
        var swappedInOneStep = false

        do {
            if currentExists {
                log.info("Moving current app to backup...")

                // Ensure the backup directory exists
                let backupParent = backupBundle.deletingLastPathComponent()
                try fileManager.createDirectory(at: backupParent, withIntermediateDirectories: true)

                // Check if backup already exists and remove it if necessary
                if fileManager.fileExists(atPath: backupBundle.path) {
                    log.warn("Backup already exists at \(backupBundle.path), removing it first")
                    try fileManager.removeItem(at: backupBundle)
                }

                do {
                    try BundleExchange.swap(current, staged)
                    swappedInOneStep = true

                    // The old app is now at the staging path
                    try fileManager.moveItem(at: staged, to: backupBundle)
                } catch where !swappedInOneStep {
                    log.warn("Couldn't swap in one step, moving instead: \(error.localizedDescription)")
                    try fileManager.moveItem(at: current, to: backupBundle)
                    try fileManager.moveItem(at: staged, to: current)
                }
                log.info("Current app backed up to: \(backupBundle.path)")
            } else {
                log.info("No existing app at destination, installing staged app directly")
                try fileManager.moveItem(at: staged, to: current)
            }

            log.info("New app installed at: \(current.path)")

            // Verify the atomic swap was successful
            try verifySwapSuccess(current: current, backupBundle: backupBundle, staged: staged, expectBackup: currentExists)
            log.success("Atomic swap completed and verified successfully!")
        } catch {
            log.error("Atomic swap failed: \(error)")
            log.error("Current: \(current.path), Staged: \(staged.path), Backup: \(backupBundle.path)")
            log.error("Current exists: \(fileManager.fileExists(atPath: current.path))")
            log.error("Staged exists: \(fileManager.fileExists(atPath: staged.path))")
            log.error("Backup exists: \(fileManager.fileExists(atPath: backupBundle.path))")

            if swappedInOneStep, fileManager.fileExists(atPath: staged.path) {
                try BundleExchange.swap(current, staged)
                log.info("Swapped the old app back into place")
            } else if currentExists, fileManager.fileExists(atPath: backupBundle.path) {
                try restoreFromRollbackSnapshot(currentURL: current, backupBundleURL: backupBundle)
            }
            throw error
        }
    }

    private func restoreFromRollbackSnapshot(currentURL: URL, backupBundleURL: URL) throws {
        log.info("Attempting to restore from rollback snapshot")

        guard fileManager.fileExists(atPath: backupBundleURL.path) else {
            log.warn("Rollback snapshot not found at \(backupBundleURL.path)")
            return
        }

        if fileManager.fileExists(atPath: currentURL.path) {
            try fileManager.removeItem(at: currentURL)
        }

        try fileManager.moveItem(at: backupBundleURL, to: currentURL)
        try BundleUtilities.verifyBundleStructure(currentURL)
        log.success("Restored application from rollback snapshot")
    }

    private func verifySwapSuccess(current: URL, backupBundle: URL, staged: URL, expectBackup: Bool = true) throws {
        log.debug("Verifying atomic swap success...")

        if expectBackup {
            // 1. Verify backup was created successfully
            guard fileManager.fileExists(atPath: backupBundle.path) else {
                throw UpdateError.installationFailed("Atomic swap verification failed: Backup not found at expected location: \(backupBundle.path)")
            }

            // Verify backup has correct bundle structure
            try BundleUtilities.verifyBundleStructure(backupBundle)
            log.debug("Backup bundle structure verified")

            // Verify backup has a valid Info.plist and version
            guard let backupPlist = BundleUtilities.infoDictionary(of: backupBundle),
                  let backupVersion = backupPlist["CFBundleShortVersionString"] as? String,
                  !backupVersion.isEmpty else {
                throw UpdateError.installationFailed("Atomic swap verification failed: Backup app version information is invalid")
            }

            log.debug("Backup version verified: \(backupVersion)")
        } else {
            log.debug("No existing destination app to back up before swap")
        }

        // 2. Verify new app was installed successfully
        guard fileManager.fileExists(atPath: current.path) else {
            throw UpdateError.installationFailed("Atomic swap verification failed: New app not found at expected location: \(current.path)")
        }

        // Verify new app has correct bundle structure
        try BundleUtilities.verifyBundleStructure(current)
        log.debug("New app bundle structure verified")

        // Verify new app has a valid Info.plist and version
        guard let plist = BundleUtilities.infoDictionary(of: current),
              let version = plist["CFBundleShortVersionString"] as? String,
              !version.isEmpty else {
            throw UpdateError.installationFailed("Atomic swap verification failed: New app version information is invalid")
        }

        log.debug("New app version verified: \(version)")

        // 3. Verify staging area is clean (should be empty after move)
        if fileManager.fileExists(atPath: staged.path) {
            log.warn("Staging area still exists (this is usually fine): \(staged.path)")
        }

        // 4. Verify file sizes are reasonable (basic sanity check)
        let currentSize = try fileManager.calculateDirectorySize(current)

        if expectBackup {
            let backupSize = try fileManager.calculateDirectorySize(backupBundle)
            guard backupSize > 0 else {
                throw UpdateError.installationFailed("Atomic swap verification failed: Backup appears to be empty or invalid")
            }
            log.debug("Backup size verified: \(backupSize.formattedBytes)")
        }

        guard currentSize > 0 else {
            throw UpdateError.installationFailed("Atomic swap verification failed: New app appears to be empty or invalid")
        }

        log.debug("New app size verified: \(currentSize.formattedBytes)")
        log.debug("Atomic swap verification completed")
    }

    private func verifyPrivilegedSwapCompletion(current: URL, backupBundle: URL, staged: URL) throws {
        try verifySwapSuccess(current: current, backupBundle: backupBundle, staged: staged)
        try verifyPrivilegedInstalledOwnership(current: current)
    }

    private func verifyPrivilegedInstalledOwnership(current currentURL: URL) throws {
        let attributes = try fileManager.attributesOfItem(atPath: currentURL.path)

        guard let ownerID = attributes[.ownerAccountID] as? NSNumber else {
            throw UpdateError.installationFailed(
                "Privileged install verification failed: could not read owner for \(currentURL.path)"
            )
        }

        guard ownerID.intValue == 0 else {
            throw UpdateError.installationFailed(
                "Privileged install verification failed: expected root ownership at \(currentURL.path), found uid \(ownerID.intValue)"
            )
        }
    }

    /// Generates a unique rollback token and verifies its destination does not already exist.
    private func createTransientRollbackID() throws -> String {
        let rollbackRoot = rollbackRootDirectory
        try fileManager.createDirectory(at: rollbackRoot, withIntermediateDirectories: true)

        let timestampFormatter = DateFormatter()
        timestampFormatter.dateFormat = "yyyyMMdd_HHmmss"
        let timestamp = timestampFormatter.string(from: Date())
        let currentVersion = Bundle.main.appVersion ?? "unknown"
        let rollbackID = "rollback_\(currentVersion)_\(timestamp)_\(UUID().uuidString.lowercased())"
        let rollbackURL = rollbackRootDirectory.appendingPathComponent(rollbackID, isDirectory: true)

        guard !fileManager.fileExists(atPath: rollbackURL.path) else {
            throw UpdateError.installationFailed(
                "Rollback path already exists for generated ID \(rollbackID)"
            )
        }

        return rollbackID
    }

    private func archiveRollbackSnapshotIfPresent(at rollbackURL: URL) async {
        guard fileManager.fileExists(atPath: rollbackURL.path) else {
            return
        }

        do {
            _ = try await backupManager.backup(fileURL: rollbackURL)
        } catch {
            log.warn("Could not archive rollback snapshot at \(rollbackURL.path): \(error.localizedDescription)")
        }
    }

    // MARK: - Final Verification

    private func performFinalVerification(manifest: UpdateManifest) async throws {
        log.info("Performing comprehensive installation verification")

        // Verify app can be read
        guard fileManager.isReadableFile(atPath: installedAppURL.path) else {
            throw UpdateError.installationFailed("Installed application is not readable")
        }

        // Comprehensive bundle validation
        try validateAppBundle(installedAppURL, manifest: manifest)

        log.success("Comprehensive verification completed")
    }

    // MARK: - Pre-Restart Verification

    private func performPreRestartSafetyChecks() throws {
        log.info("Performing pre-restart verification")

        // Final check that app exists
        guard fileManager.fileExists(atPath: installedAppURL.path) else {
            throw UpdateError.installationFailed("Application missing before restart")
        }

        // Final structure check
        try BundleUtilities.verifyBundleStructure(installedAppURL)

        // Check executable exists and has permissions
        let executablePath = try BundleUtilities.executablePath(for: installedAppURL)
        guard fileManager.fileExists(atPath: executablePath.path) else {
            throw UpdateError.installationFailed("Application executable missing before restart")
        }

        let attributes = try fileManager.attributesOfItem(atPath: executablePath.path)
        let permissions = attributes[.posixPermissions] as? NSNumber
        guard let permissions, permissions.intValue & 0o111 != 0 else {
            throw UpdateError.installationFailed("Application executable lacks execute permissions before restart")
        }

        log.success("Pre-restart verification passed")
    }

    // MARK: - Standard Methods

    private func performSafeCleanup(_ extractedURL: URL, _ downloadURL: URL) async throws {
        log.info("Performing safe cleanup of temporary files")

        let cleanupOperations = [
            (extractedURL, "extraction directory"),
            (downloadURL, "download file")
        ]

        for (url, description) in cleanupOperations {
            if fileManager.fileExists(atPath: url.path) {
                do {
                    try fileManager.removeItem(at: url)
                    log.debug("Removed \(description): \(url.path)")
                } catch {
                    log.warn("Failed to clean up \(description): \(error)")
                    // Don't fail installation for cleanup issues
                }
            }
        }

        log.success("Safe cleanup completed")
    }

    // MARK: - Utility Methods

    private func getAvailableDiskSpace() throws -> Int64 {
        let attributes = try fileManager.attributesOfFileSystem(forPath: NSHomeDirectory())
        return attributes[.systemFreeSize] as? Int64 ?? 0
    }
}

// MARK: - AppLocation

enum AppLocation: CustomStringConvertible, Equatable {
    case systemApplications
    case userApplications
    case other(String)
    /// Gatekeeper is running a quarantined copy from a read-only App Translocation mount.
    case translocated(String)
    case readOnlyVolume(String)

    static var current: AppLocation {
        let bundlePath = Bundle.main.bundlePath
        return classify(
            bundlePath: bundlePath,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path,
            isOnReadOnlyVolume: isOnReadOnlyVolume(bundlePath)
        )
    }

    static func classify(bundlePath: String, homeDirectory: String, isOnReadOnlyVolume: Bool) -> AppLocation {
        if isOnReadOnlyVolume {
            return bundlePath.contains("/AppTranslocation/") ? .translocated(bundlePath) : .readOnlyVolume(bundlePath)
        }

        let userAppsPath = (homeDirectory as NSString).appendingPathComponent("Applications")
        let systemAppsPath = "/Applications"

        if bundlePath.hasPrefix(systemAppsPath) {
            return .systemApplications
        } else if bundlePath.hasPrefix(userAppsPath) {
            return .userApplications
        } else {
            return .other(bundlePath)
        }
    }

    var requiresRelocation: Bool {
        switch self {
        case .translocated, .readOnlyVolume: true
        case .systemApplications, .userApplications, .other: false
        }
    }

    var description: String {
        switch self {
        case .systemApplications: "/Applications"
        case .userApplications: "~/Applications"
        case let .other(path): path
        case let .translocated(path): "\(path) (translocated)"
        case let .readOnlyVolume(path): "\(path) (read-only volume)"
        }
    }

    static func isOnReadOnlyVolume(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        return info.f_flags & UInt32(MNT_RDONLY) != 0
    }
}
