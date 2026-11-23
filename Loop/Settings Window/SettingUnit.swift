//
//  SettingUnit.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-18.
//

import SwiftUI

/// How a slider shows and steps a setting's value.
enum SettingUnit {
    case points
    case percent
    case seconds

    var symbol: Text {
        switch self {
        case .points: Text("pt", comment: "Unit symbol: points")
        case .percent: Text("%", comment: "Unit symbol: percentage")
        case .seconds: Text("s", comment: "Unit symbol: seconds")
        }
    }

    var decimalPlaces: Int {
        switch self {
        case .points, .seconds: 1
        case .percent: 2
        }
    }

    var format: FloatingPointFormatStyle<Double> {
        switch self {
        case .points, .percent: .number.precision(.fractionLength(0...decimalPlaces))
        case .seconds: .number.precision(.fractionLength(decimalPlaces))
        }
    }

    var sliderStep: Double {
        switch self {
        case .points, .percent: 1
        case .seconds: 0.1
        }
    }

    /// Whether the slider shows tick marks and snaps while dragging, rather than snapping on release.
    var showsSliderTicks: Bool {
        self == .seconds
    }

    /// For values that don't come from a slider, such as after a change of unit
    func rounded(_ value: Double) -> Double {
        let scale = pow(10, Double(decimalPlaces))
        return (value * scale).rounded() / scale
    }
}
