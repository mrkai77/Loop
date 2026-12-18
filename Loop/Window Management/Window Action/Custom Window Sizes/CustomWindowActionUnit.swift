//
//  CustomWindowActionUnit.swift
//  Loop
//
//  Created by Kai Azim on 2024-01-01.
//

import SwiftUI

enum CustomWindowActionUnit: Int, Codable, CaseIterable, Identifiable {
    var id: Self { self }

    case pixels = 0
    case percentage = 1

    /// How the editor shows these lengths. Pixels were always screen points, and keep their name on disk.
    var setting: SettingUnit {
        switch self {
        case .pixels: .points
        case .percentage: .percent
        }
    }
}
