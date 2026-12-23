//
//  UpdateDownloader.swift
//  Loop
//
//  Created by Kami on 2026-01-22.
//

import Foundation
import os
import Scribe

@Loggable
@MainActor
final class UpdateDownloader {
    private(set) var isDownloading = false
    private var loopSupportDirectory: URL { LoopSupportPaths.loopDirectory(homeDirectory: FileManager.default.homeDirectoryForCurrentUser) }

    func downloadUpdate(
        manifest: UpdateManifest,
        progress: @escaping @MainActor @Sendable (UpdateProgress) -> ()
    ) async throws -> URL {
        guard !isDownloading else {
            throw DownloadError.downloadInProgress
        }

        guard let downloadURL = URL(string: manifest.downloadUrl) else {
            throw DownloadError.invalidURL(manifest.downloadUrl)
        }

        log.info("Starting download - URL: \(manifest.downloadUrl), Version: \(manifest.version)")

        try FileManager.default.createDirectory(
            at: loopSupportDirectory,
            withIntermediateDirectories: true
        )

        isDownloading = true
        defer { isDownloading = false }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30.0
        config.timeoutIntervalForResource = 60 * 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1

        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let progressObserver = DownloadProgressObserver { fraction, received, expected in
            Task { @MainActor in
                // Updates that arrive after the download returns would move the bar backwards
                guard self.isDownloading else { return }
                progress(UpdateProgress(phase: .downloading, percentage: fraction, bytesDownloaded: received, totalBytes: expected))
            }
        }
        defer { progressObserver.stop() }

        let temporaryURL: URL
        let response: URLResponse
        do {
            (temporaryURL, response) = try await session.download(from: downloadURL, delegate: progressObserver)
        } catch let error as URLError {
            log.error("Download failed: \(error.localizedDescription)")
            throw DownloadError.networkError(error)
        } catch {
            log.error("Download failed: \(error.localizedDescription)")
            throw DownloadError.unknown(error)
        }

        if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw DownloadError.networkError(.init(URLError.Code(rawValue: httpResponse.statusCode)))
        }

        log.info("Download completed - Temp Location: \(temporaryURL.path)")

        let finalURL = try FileOperations.moveDownloadedFile(
            from: temporaryURL,
            originalURL: downloadURL,
            to: loopSupportDirectory
        )
        try FileValidator.validateDownloadedFile(at: finalURL)
        return finalURL
    }
}

// MARK: - DownloadProgressObserver

/// Async downloads don't send `didWriteData` to their task delegate, so progress comes from the task's `Progress` instead.
private final class DownloadProgressObserver: NSObject, URLSessionTaskDelegate, Sendable {
    private let observation = OSAllocatedUnfairLock<NSKeyValueObservation?>(uncheckedState: nil)
    private let report: @Sendable (_ fraction: Double, _ received: Int64, _ expected: Int64) -> ()

    init(report: @escaping @Sendable (_ fraction: Double, _ received: Int64, _ expected: Int64) -> ()) {
        self.report = report
    }

    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        let newObservation = task.progress.observe(\.fractionCompleted) { progress, _ in
            report(progress.fractionCompleted, task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
        }
        observation.withLockUnchecked { $0 = newObservation }
    }

    func stop() {
        observation.withLockUnchecked { observation in
            observation?.invalidate()
            observation = nil
        }
    }
}

// MARK: - FileOperations

@Loggable(style: .static)
private enum FileOperations {
    static func moveDownloadedFile(from tempLocation: URL, originalURL: URL, to loopDir: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: tempLocation.path) else {
            log.error("Downloaded file does not exist at \(tempLocation.path)")
            throw DownloadError.fileValidationFailed("File doesn't exist at temporary download directory")
        }

        // Preserve original filename instead of renaming to "LoopUpdate.zip"
        let originalFilename = originalURL.lastPathComponent
        let finalURL = loopDir.appendingPathComponent(originalFilename)
        let tempFinalURL = loopDir.appendingPathComponent("\(originalFilename).tmp")

        log.info("Moving downloaded file - From: \(tempLocation.path), To: \(finalURL.path), Original: \(originalURL.absoluteString)")

        // Move to Application Support/Loop/Loop.zip.tmp
        try? FileManager.default.removeItem(at: tempFinalURL)
        try FileManager.default.moveItem(at: tempLocation, to: tempFinalURL)

        // Rename to to Application Support/Loop/Loop.zip
        try? FileManager.default.removeItem(at: finalURL)
        try FileManager.default.moveItem(at: tempFinalURL, to: finalURL)

        log.info("File moved successfully to: \(finalURL.path)")

        return finalURL
    }
}

// MARK: - FileValidator

private enum FileValidator {
    static func validateDownloadedFile(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DownloadError.fileValidationFailed("Downloaded file does not exist")
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileSize = attributes[.size] as? Int64, fileSize > 0 else {
            throw DownloadError.fileValidationFailed("Downloaded file is empty")
        }
    }
}

// MARK: - DownloadError

enum DownloadError: LocalizedError {
    case downloadInProgress
    case invalidURL(String)
    case environmentError(String)
    case insufficientDiskSpace(available: Int64, required: Int64)
    case fileValidationFailed(String)
    case networkError(URLError)
    case unknown(Error)

    var errorDescription: String? {
        switch self {
        case .downloadInProgress:
            return "A download is already in progress"
        case let .invalidURL(url):
            return "Invalid download URL: \(url)"
        case let .environmentError(message):
            return "Environment error: \(message)"
        case let .insufficientDiskSpace(available, required):
            let availableMB = available / 1_048_576
            let requiredMB = required / 1_048_576
            return "Insufficient disk space: \(availableMB)MB available, \(requiredMB)MB required"
        case let .fileValidationFailed(reason):
            return "File validation failed: \(reason)"
        case let .networkError(urlError):
            return "Network error: \(urlError.localizedDescription)"
        case let .unknown(error):
            return "Unknown error: \(error.localizedDescription)"
        }
    }
}
