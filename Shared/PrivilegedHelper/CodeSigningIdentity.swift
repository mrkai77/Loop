//
//  CodeSigningIdentity.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-23.
//

import Foundation
import Security

enum CodeSigningIdentity {
    /// The running process's team ID, or nil for ad-hoc and unsigned builds.
    static var currentTeamIdentifier: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }

        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let information = information as? [String: Any] else {
            return nil
        }

        return information[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Requires an Apple-issued certificate from the running process's team; nil when the process has no team ID.
    static func sameTeamRequirement() throws -> SecRequirement? {
        guard let teamIdentifier = currentTeamIdentifier, !teamIdentifier.isEmpty else { return nil }

        guard teamIdentifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecCSInvalidAttributeValues), userInfo: [
                NSLocalizedDescriptionKey: "Unexpected team ID: \(teamIdentifier)"
            ])
        }

        var requirement: SecRequirement?
        let requirementText = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
        let status = SecRequirementCreateWithString(requirementText as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        return requirement
    }
}
