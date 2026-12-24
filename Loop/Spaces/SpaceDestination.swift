//
//  SpaceDestination.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-23.
//

enum SpaceDestination: CustomStringConvertible {
    case previousSpace
    case nextSpace
    case desktop(UInt)

    var description: String {
        switch self {
        case .previousSpace: "previous space"
        case .nextSpace: "next space"
        case let .desktop(n): "desktop \(n)"
        }
    }

    var desktopNumber: UInt? {
        if case let .desktop(number) = self {
            return number
        }
        return nil
    }
}
