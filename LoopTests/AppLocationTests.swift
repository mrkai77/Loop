import Foundation
@testable import Loop
import Testing

struct AppLocationTests {
    private let home = "/Users/test"

    @Test func translocatedMountRequiresRelocation() {
        let path = "/private/var/folders/4m/abc/T/AppTranslocation/D0885F38-1C8B-48F8-93B0-77488F65EE29/d/Loop.app"
        let location = AppLocation.classify(bundlePath: path, homeDirectory: home, isOnReadOnlyVolume: true)

        #expect(location == .translocated(path))
        #expect(location.requiresRelocation)
    }

    @Test func diskImageRequiresRelocation() {
        let path = "/Volumes/Loop/Loop.app"
        let location = AppLocation.classify(bundlePath: path, homeDirectory: home, isOnReadOnlyVolume: true)

        #expect(location == .readOnlyVolume(path))
        #expect(location.requiresRelocation)
    }

    @Test func writableLocationsKeepExistingClassification() {
        #expect(AppLocation.classify(bundlePath: "/Applications/Loop.app", homeDirectory: home, isOnReadOnlyVolume: false) == .systemApplications)
        #expect(AppLocation.classify(bundlePath: "/Users/test/Applications/Loop.app", homeDirectory: home, isOnReadOnlyVolume: false) == .userApplications)
        #expect(AppLocation.classify(bundlePath: "/Users/test/Desktop/Loop.app", homeDirectory: home, isOnReadOnlyVolume: false) == .other("/Users/test/Desktop/Loop.app"))
    }

    @Test func translocationPathOnWritableVolumeDoesNotRequireRelocation() {
        let path = "/Users/test/AppTranslocation/Loop.app"
        let location = AppLocation.classify(bundlePath: path, homeDirectory: home, isOnReadOnlyVolume: false)

        #expect(!location.requiresRelocation)
    }

    @Test func sameAppChecksBundleIdentifier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func makeBundle(_ name: String, identifier: String, packageType: String = "APPL") throws -> URL {
            let bundle = root.appendingPathComponent(name, isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try (["CFBundleIdentifier": identifier, "CFBundlePackageType": packageType] as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
            return bundle
        }

        let loop = try makeBundle("Loop.app", identifier: "com.example.loop")
        let other = try makeBundle("Other.app", identifier: "com.example.other")
        let framework = try makeBundle("Loop.framework", identifier: "com.example.loop", packageType: "FMWK")

        #expect(AppLocation.isSameApp(at: loop, bundleIdentifier: "com.example.loop"))
        #expect(!AppLocation.isSameApp(at: other, bundleIdentifier: "com.example.loop"))
        #expect(!AppLocation.isSameApp(at: framework, bundleIdentifier: "com.example.loop"))
        #expect(!AppLocation.isSameApp(at: root.appendingPathComponent("Missing.app"), bundleIdentifier: "com.example.loop"))
        #expect(!AppLocation.isSameApp(at: loop, bundleIdentifier: nil))
    }
}
