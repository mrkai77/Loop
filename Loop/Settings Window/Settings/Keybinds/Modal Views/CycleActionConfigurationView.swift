//
//  CycleActionConfigurationView.swift
//  Loop
//
//  Created by Kai Azim on 2024-05-03.
//

import Defaults
import Luminare
import SwiftUI

struct CycleActionConfigurationView: View {
    @Environment(\.luminareAnimation) private var luminareAnimation
    @BindingLinks private var linkResolver

    @Binding private var action: WindowAction
    @Binding private var isPresented: Bool

    @State private var selectedSteps = Set<CycleStep>()

    init(action: Binding<WindowAction>, isPresented: Binding<Bool>) {
        self._action = action
        self._isPresented = isPresented
    }

    var body: some View {
        LuminareForm {
            LuminareSection(outerPadding: 0) {
                LuminareTextField(
                    linkResolver.resolvingCycle(of: action).getName(),
                    text: Binding(get: { action.name ?? "" }, set: { action.name = $0 })
                )
                .luminareFilledStates(.none)
                .luminareBorderedStates(.none)
            }

            LuminareSection(outerPadding: 0) {
                LuminareButtonRow {
                    Button(String(localized: "Add", comment: "Used to add items to a list")) {
                        if action.cycle == nil {
                            action.cycle = []
                        }

                        action.cycle?.append(CycleStep(target: .action(WindowAction(.noAction))))
                    }

                    Button(String(localized: "Remove", comment: "Used to remove items from a list"), role: .destructive) {
                        action.cycle?.removeAll(where: { selectedSteps.contains($0) })
                    }
                    .disabled(selectedSteps.isEmpty)
                }
                .luminareRoundingBehavior(top: true)

                LuminareList(
                    items: Binding(
                        get: {
                            action.cycle ?? []
                        },
                        set: { newValue in
                            action.cycle = newValue
                        }
                    ),
                    selection: $selectedSteps,
                    id: \.id
                ) { item in
                    CycleStepItemView(step: item, index: action.cycle?.firstIndex(of: item.wrappedValue) ?? 0)
                } emptyView: {
                    VStack {
                        Text("Nothing to cycle through")
                            .font(.title3)
                        Text("Click “Add” to add an action")
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .padding()
                }
                .luminareRoundingBehavior(bottom: true)
                .luminareListFixedHeight(until: 275)
                .scrollIndicators(.never)
            }

            Button {
                isPresented = false
            } label: {
                Text("Done", comment: "Label for a button that closes a modal window")
            }
            .buttonStyle(.luminare(overrideUseMainStyle: true))
            .luminareCornerRadius(8)
        }
        // The window resizes to fit, so adding or removing a step moves everything below the list
        .animation(luminareAnimation, value: action.cycle?.count)
        .onAppear {
            action.fillDefaults()
        }
    }
}
