//
//  GesturesConfigurationView.swift
//  Loop
//
//  Created by Kai Azim on 2026-04-16.
//

import Defaults
import Luminare
import SwiftUI

final class GesturesConfigurationModel: ObservableObject {
    @Published var selectedGestures = Set<GestureBinding>()
}

struct GesturesConfigurationView: View {
    @Environment(\.luminareAnimation) private var luminareAnimation
    @EnvironmentObject private var windowModel: SettingsWindowManager
    @StateObject private var model = GesturesConfigurationModel()

    @Default(.enableGestures) private var enableGestures
    @Default(.gestures) private var gestures
    @BindingLinks private var linkResolver

    private var selectedAction: WindowAction? {
        guard model.selectedGestures.count == 1, let selected = model.selectedGestures.first else { return nil }
        return gestures.first { $0.id == selected.id }?.resolvedAction(with: linkResolver)
    }

    private var conflictingGestureIDs: Set<UUID> {
        GestureBinding.conflictingIDs(in: gestures)
    }

    private var radialMenuOverrideIDs: Set<UUID> {
        GestureBinding.radialMenuOverrideIDs(in: gestures)
    }

    var body: some View {
        LuminareForm {
            settingsSection

            if enableGestures {
                gesturesSection
            }
        }
        .animation(luminareAnimation, value: enableGestures)
    }

    private var settingsSection: some View {
        LuminareSection {
            LuminareToggle(String(localized: "Trackpad gestures", comment: "Toggle in gestures settings"), isOn: $enableGestures)
        }
    }

    private var gesturesSection: some View {
        LuminareSection {
            LuminareButtonRow {
                Button(String(localized: "Add", comment: "Used to add items to a list")) {
                    gestures.insert(
                        GestureBinding(),
                        at: 0
                    )
                }

                BindingRemoveButton(selection: Set(model.selectedGestures.map(\.identity)))
            }
            .luminareRoundingBehavior(top: true)

            LuminareList(
                items: $gestures,
                selection: $model.selectedGestures,
                id: \.id
            ) { gesture in
                GestureItemView(
                    gesture,
                    hasConflict: conflictingGestureIDs.contains(gesture.wrappedValue.id),
                    overridesRadialMenu: radialMenuOverrideIDs.contains(gesture.wrappedValue.id)
                )
            } emptyView: {
                VStack {
                    Text(String(localized: "No gestures", comment: "Empty state title in gestures settings"))
                        .font(.title3)
                    Text(String(localized: "Click “Add” to add a gesture", comment: "Empty state subtitle in gestures settings"))
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding()
            }
            .luminareRoundingBehavior(bottom: true)
            .onChange(of: selectedAction, initial: true) {
                if let action = selectedAction {
                    windowModel.isPreviewingUserSelection = true
                    windowModel.setPreviewedAction(to: action)
                } else {
                    windowModel.isPreviewingUserSelection = false
                }
            }
            .onDisappear {
                windowModel.isPreviewingUserSelection = false
            }
        } header: {
            Text("Gestures", comment: "Section header shown in gestures settings")
                .fontWeight(.medium)
        } footer: {
            Text("Continue the swipe or magnify gesture to step through cycle actions.", comment: "Section footer shown in settings")
                .font(.caption)
        }
    }
}
