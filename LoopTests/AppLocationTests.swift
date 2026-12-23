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
}
