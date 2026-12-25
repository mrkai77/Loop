import Foundation
@testable import Loop
import Testing

@MainActor
struct UpdateChannelTests {
    private let development = UpdateManifest(
        version: "1.4.3",
        buildNumber: 1888,
        downloadUrl: "https://example.invalid/Loop.zip",
        releaseNotes: .init(title: "", body: ""),
        checksums: .init(zip: ""),
        compatibility: .init(minimumOS: nil, maximumOS: nil, supportedArchitectures: []),
        channel: .development,
        publishedAt: .distantPast,
        size: 0
    )

    @Test func optingOutDiscardsTheDevelopmentOffer() async throws {
        var selected = UpdateChannel.development
        var requests: [UpdateChannel] = []
        let result = try await Updater.checkCurrentChannel(selectedChannel: { selected }) { channel in
            requests.append(channel)
            selected = .stable
            return channel == .development ? development : nil
        }

        #expect(requests == [.development, .stable])
        #expect(result == nil)
    }

    @Test func switchingAgainDuringTheRetryUsesTheFinalChannel() async throws {
        var selected = UpdateChannel.development
        var requests: [UpdateChannel] = []
        let result = try await Updater.checkCurrentChannel(selectedChannel: { selected }) { channel in
            requests.append(channel)
            if requests.count == 1 {
                selected = .stable
            } else if requests.count == 2 {
                selected = .development
            }
            return channel == .development ? development : nil
        }

        #expect(requests == [.development, .stable, .development])
        #expect(result?.channel == .development)
    }

    @Test func switchingChannelsDiscardsAnObsoleteError() async throws {
        var selected = UpdateChannel.stable
        let result = try await Updater.checkCurrentChannel(selectedChannel: { selected }) { channel in
            if channel == .stable {
                selected = .development
                throw UpdateError.incompatibleSystem("Requires a newer macOS version")
            }
            return development
        }

        #expect(result?.channel == .development)
    }

    @Test func disablingUpdatesDiscardsThePendingOffer() async throws {
        var selected: UpdateChannel? = .development
        let result = try await Updater.checkCurrentChannel(selectedChannel: { selected }) { _ in
            selected = nil
            return development
        }

        #expect(result == nil)
    }

    @Test func currentChannelErrorsStillReachTheUpdater() async {
        await #expect(throws: UpdateError.self) {
            try await Updater.checkCurrentChannel(selectedChannel: { .stable }) { _ in
                throw UpdateError.timeout
            }
        }
    }
}
