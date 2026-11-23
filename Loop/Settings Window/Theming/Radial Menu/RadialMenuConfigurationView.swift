//
//  RadialMenuConfigurationView.swift
//  Loop
//
//  Created by Kai Azim on 2024-04-19.
//

import Defaults
import Luminare
import SwiftUI

struct RadialMenuConfigurationView: View {
    @Environment(\.luminareAnimation) private var luminareAnimation
    @EnvironmentObject private var windowModel: SettingsWindowManager

    @Default(.radialMenuVisibility) private var radialMenuVisibility
    @Default(.radialMenuCornerRadius) private var radialMenuCornerRadius
    @Default(.radialMenuThickness) private var radialMenuThickness
    @Default(.enableRadialMenuCustomization) private var enableRadialMenuCustomization
    @Default(.radialMenuActions) private var radialMenuActions
    @BindingLinks private var linkResolver
    @State private var selectedRadialMenuActions: Set<RadialMenuBinding> = []

    private var selectedAction: WindowAction? {
        guard selectedRadialMenuActions.count == 1, let selected = selectedRadialMenuActions.first else { return nil }
        return radialMenuActions.first { $0.id == selected.id }?.resolvedAction(with: linkResolver)
    }

    var body: some View {
        LuminareForm {
            LuminareSection {
                LuminareToggle("Radial menu", isOn: $radialMenuVisibility)

                if radialMenuVisibility {
                    LuminareSlider(
                        "Corner radius",
                        value: $radialMenuCornerRadius.doubleBinding,
                        in: 30...50,
                        sliderStep: SettingUnit.points.sliderStep,
                        showSliderTicks: SettingUnit.points.showsSliderTicks,
                        format: SettingUnit.points.format,
                        clampsUpper: true,
                        clampsLower: true,
                        suffix: SettingUnit.points.symbol
                    )
                    .onChange(of: radialMenuCornerRadius) { _ in
                        if radialMenuCornerRadius - 1 < radialMenuThickness {
                            radialMenuThickness = radialMenuCornerRadius - 1
                        }
                    }

                    LuminareSlider(
                        "Thickness",
                        value: $radialMenuThickness.doubleBinding,
                        in: 10...35,
                        sliderStep: SettingUnit.points.sliderStep,
                        showSliderTicks: SettingUnit.points.showsSliderTicks,
                        format: SettingUnit.points.format,
                        clampsUpper: true,
                        clampsLower: true,
                        suffix: SettingUnit.points.symbol
                    )
                    .onChange(of: radialMenuThickness) { _ in
                        if radialMenuThickness + 1 > radialMenuCornerRadius {
                            radialMenuCornerRadius = radialMenuThickness + 1
                        }
                    }
                }
            }
            .animation(luminareAnimation, value: radialMenuVisibility)

            if enableRadialMenuCustomization {
                LuminareSection(
                    String(localized: "Actions", comment: "Header for radial menu section shown in settings"),
                    String(localized: "Click to step through cycle actions.", comment: "Section footer shown in settings")
                ) {
                    LuminareButtonRow {
                        Button(String(localized: "Add", comment: "Used to add items to a list")) {
                            radialMenuActions.insert(RadialMenuBinding(), at: 0)
                        }

                        BindingRemoveButton(selection: Set(selectedRadialMenuActions.map(\.identity)))
                    }
                    .luminareRoundingBehavior(top: true)

                    LuminareList(
                        items: $radialMenuActions,
                        selection: $selectedRadialMenuActions,
                        id: \.id
                    ) { action in
                        RadialMenuActionItemView(
                            action,
                            moveUp: { moveAction(action.wrappedValue, down: false) },
                            moveDown: { moveAction(action.wrappedValue, down: true) }
                        )
                    } emptyView: {
                        VStack {
                            Text("No radial menu actions")
                                .font(.title3)
                            Text("Click “Add” to add an action")
                                .font(.caption)
                        }
                        .foregroundStyle(.secondary)
                        .padding()
                    }
                    .luminareRoundingBehavior(bottom: true)
                    .onChange(of: selectedAction, perform: userSelectionChanged)
                    .onChange(of: windowModel.previewedParentAction ?? windowModel.previewedAction, perform: previewedActionChanged)
                    .onDisappear {
                        windowModel.isPreviewingUserSelection = false
                    }
                }
            }
        }
    }

    private func moveAction(_ action: RadialMenuBinding, down: Bool) {
        guard
            let index = radialMenuActions.firstIndex(where: { $0.id == action.id })
        else { return }

        let newIndex = index + (down ? 1 : -1)
        guard radialMenuActions.indices.contains(newIndex) else { return }

        radialMenuActions.move(
            fromOffsets: IndexSet(integer: index),
            toOffset: newIndex > index ? newIndex + 1 : newIndex
        )
    }

    private func userSelectionChanged(_ newValue: WindowAction?) {
        if let newValue {
            windowModel.isPreviewingUserSelection = true
            windowModel.setPreviewedAction(to: newValue)
        } else {
            windowModel.isPreviewingUserSelection = false
        }
    }

    private func previewedActionChanged(_ newAction: WindowAction) {
        guard windowModel.isPreviewingUserSelection else {
            return
        }

        let resolver = BindingLinkResolver.current
        if let match = radialMenuActions.first(where: { $0.id == newAction.id })
            ?? radialMenuActions.first(where: { $0.runs(newAction, with: resolver) }) {
            selectedRadialMenuActions = [match]
        } else {
            selectedRadialMenuActions = []
        }
    }
}
