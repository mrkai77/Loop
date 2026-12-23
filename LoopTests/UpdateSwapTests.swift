//
//  UpdateSwapTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-23.
//

import Foundation
@testable import Loop
import Security
import Testing

struct UpdateSwapTests {
    @Test
    func swapExchangesBothItems() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LoopSwapTest_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = directory.appendingPathComponent("First.app")
        let second = directory.appendingPathComponent("Second.app")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try "old".write(to: first.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
        try "new".write(to: second.appendingPathComponent("marker"), atomically: true, encoding: .utf8)

        try BundleExchange.swap(first, second)

        #expect(try String(contentsOf: first.appendingPathComponent("marker"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: second.appendingPathComponent("marker"), encoding: .utf8) == "old")
    }

    @Test
    func swapFailsWhenAnItemIsMissing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LoopSwapTest_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }

        let existing = directory.appendingPathComponent("Existing.app")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) {
            try BundleExchange.swap(existing, directory.appendingPathComponent("Missing.app"))
        }
        #expect(FileManager.default.fileExists(atPath: existing.path))
    }

    @Test
    func runningAppSatisfiesItsOwnTeamRequirement() throws {
        guard let requirement = try CodeSigningIdentity.sameTeamRequirement() else { return }

        var staticCode: SecStaticCode?
        #expect(SecStaticCodeCreateWithPath(URL(fileURLWithPath: Bundle.main.bundlePath) as CFURL, [], &staticCode) == errSecSuccess)
        let code = try #require(staticCode)
        #expect(SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess)
    }
}
