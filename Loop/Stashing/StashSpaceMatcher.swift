//
//  StashSpaceMatcher.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import CoreGraphics
import SwiftUI

enum StashSpaceMatcher {
    /// A window with unknown spaces, or an unknown reference space, matches any space
    static func matches(_ windowSpaceIDs: [UInt64], _ referenceSpaceID: UInt64?) -> Bool {
        guard !windowSpaceIDs.isEmpty, let referenceSpaceID else { return true }
        return windowSpaceIDs.contains(referenceSpaceID)
    }

    /// Windows shown on all desktops belong to several spaces, so any shared space counts
    static func shareSpace(_ windowSpaceIDs: [UInt64], _ otherSpaceIDs: [UInt64]) -> Bool {
        windowSpaceIDs.isEmpty || otherSpaceIDs.isEmpty || !Set(windowSpaceIDs).isDisjoint(with: otherSpaceIDs)
    }

    static func currentSpaceID(on screen: NSScreen) -> UInt64? {
        screen.managedDisplay?.currentSpace.id ?? SkyLightToolBelt.activeSpaceID()
    }
}
