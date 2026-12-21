//
//  ProcessInfo+Extensions.swift
//  Loop
//
//  Created by Kai Azim on 2026-09-24.
//

import Foundation

extension ProcessInfo {
    /// Whether an environment variable is set to `1`, `true` or `yes`.
    func isEnvironmentFlagEnabled(_ name: String) -> Bool {
        guard let value = environment[name] else { return false }
        return ["1", "true", "yes"].contains(value.lowercased())
    }
}
