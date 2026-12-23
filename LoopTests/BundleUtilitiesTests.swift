import Foundation
@testable import Loop
import Testing

struct BundleUtilitiesTests {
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

        #expect(BundleUtilities.isSameApp(at: loop, bundleIdentifier: "com.example.loop"))
        #expect(!BundleUtilities.isSameApp(at: other, bundleIdentifier: "com.example.loop"))
        #expect(!BundleUtilities.isSameApp(at: framework, bundleIdentifier: "com.example.loop"))
        #expect(!BundleUtilities.isSameApp(at: root.appendingPathComponent("Missing.app"), bundleIdentifier: "com.example.loop"))
        #expect(!BundleUtilities.isSameApp(at: loop, bundleIdentifier: nil))
    }
}
