//
//  CommandLineToolLinkTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

import Foundation
@testable import Loop
import Testing

struct CommandLineToolLinkTests {
    @Test func classifiesOnlyLoopMainExecutablesAsManaged() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        func bundle(_ name: String, identifier: String?) throws -> URL {
            let url = temp.appendingPathComponent(name + ".app", isDirectory: true)
            try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/MacOS", isDirectory: true), withIntermediateDirectories: true)
            var plist: [String: Any] = ["CFBundleExecutable": "Loop"]
            if let identifier { plist["CFBundleIdentifier"] = identifier }
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            return url
        }

        let app = try bundle("Loop", identifier: PrivilegedHelperConstants.appBundleIdentifier)
        let target = app.appendingPathComponent("Contents/MacOS/Loop")
        try Data().write(to: target)
        let classify: (URL) -> CommandLineToolLinkState = { url in
            PrivilegedHelperConstants.classifyCommandLineToolLink(destinationURL: url, isOwnedByRoot: true)
        }
        #expect(classify(target) == .loopManaged(destinationURL: target, isOwnedByRoot: true))

        let gone = temp.appendingPathComponent("Gone.app/Contents/MacOS/Loop")
        #expect(classify(gone) == .loopManaged(destinationURL: gone, isOwnedByRoot: true))

        let foreign = try bundle("Other", identifier: "example.foreign")
        #expect(classify(foreign.appendingPathComponent("Contents/MacOS/Loop")) == .occupied)
        let unidentified = try bundle("Unidentified", identifier: nil)
        #expect(classify(unidentified.appendingPathComponent("Contents/MacOS/Loop")) == .occupied)
        #expect(classify(temp.appendingPathComponent("Loop.app/Contents/MacOS/Helper")) == .occupied)
        #expect(classify(temp.appendingPathComponent("bin/Loop")) == .occupied)

        let foreignExecutable = foreign.appendingPathComponent("Contents/MacOS/Loop")
        try FileManager.default.createSymbolicLink(at: foreignExecutable, withDestinationURL: target)
        #expect(classify(foreignExecutable) == .occupied)
        let otherExecutable = app.appendingPathComponent("Contents/MacOS/Helper")
        try FileManager.default.createSymbolicLink(at: otherExecutable, withDestinationURL: target)
        #expect(classify(otherExecutable) == .occupied)

        #expect(PrivilegedHelperConstants.classifyCommandLineToolLink(destinationURL: target, isOwnedByRoot: false) { _ in PrivilegedHelperConstants.appBundleIdentifier } == .loopManaged(destinationURL: target, isOwnedByRoot: false))
    }

    @Test func resolvesBundleAndDeclaredExecutable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let bundle = root.appendingPathComponent("Renamed.app", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist: [String: Any] = ["CFBundleIdentifier": PrivilegedHelperConstants.appBundleIdentifier, "CFBundleExecutable": "Loop"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let executable = bundle.appendingPathComponent("Contents/MacOS/Loop")
        #expect(PrivilegedHelperConstants.commandLineToolURL(inBundle: bundle) == LoopSupportPaths.canonical(executable))
        #expect(PrivilegedHelperConstants.appBundleURL(containingCommandLineTool: executable) == bundle)
        #expect(PrivilegedHelperConstants.appBundleURL(containingCommandLineTool: bundle.appendingPathComponent("Contents/MacOS/Helper")) == nil)
    }
}
