//
//  CycleStepItemView.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-23.
//

import Luminare
import SwiftUI

struct CycleStepItemView: View {
    @State private var target: BindingTarget
    @Binding private var step: CycleStep
    let index: Int

    init(step: Binding<CycleStep>, index: Int) {
        self.target = step.wrappedValue.target
        self._step = step
        self.index = index
    }

    private var editableTarget: Binding<BindingTarget> {
        Binding(
            get: { target },
            set: { newValue in
                target = newValue
                step.target = newValue
            }
        )
    }

    var body: some View {
        BindingRow(trailingSpacing: 6) {
            BindingActionSelection(
                target: editableTarget,
                owner: nil,
                help: "Customize this step’s action."
            )
        } trailing: {
            Text("\(index + 1)")
                .frame(width: 27, height: 27)
                .luminareSurface()
                .luminareCornerRadius(8)
        }
        .padding(.horizontal, 12)
        .onChange(of: step.target) { if $0 != target { target = $0 } }
    }
}
