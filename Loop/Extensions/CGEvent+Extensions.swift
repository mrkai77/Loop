//
//  CGEvent+Extensions.swift
//  Loop
//
//  Created by Kai Azim on 2023-12-23.
//

import Cocoa

extension CGEvent {
    static var mouseLocation: CGPoint? {
        CGEvent(source: nil)?.location
    }

    /// Set on events Loop posts itself, so its own event taps let them through
    private static let loopMarker: Int64 = 0x4C4F_4F50

    var isPostedByLoop: Bool {
        getIntegerValueField(.eventSourceUserData) == Self.loopMarker
    }

    func markAsPostedByLoop() {
        setIntegerValueField(.eventSourceUserData, value: Self.loopMarker)
    }
}
