//
//  BundleExchange.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-23.
//

import Darwin
import Foundation

enum BundleExchange {
    /// Swaps two items in one step with `RENAME_SWAP`, so neither path is ever empty. Both must be on the same volume.
    static func swap(_ firstURL: URL, _ secondURL: URL) throws {
        guard renamex_np(firstURL.path, secondURL.path, UInt32(RENAME_SWAP)) == 0 else {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                NSLocalizedDescriptionKey: "Couldn't swap \(firstURL.path) with \(secondURL.path): \(String(cString: strerror(code)))"
            ])
        }
    }
}
