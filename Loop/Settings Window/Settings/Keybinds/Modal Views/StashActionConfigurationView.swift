//
//  StashActionConfigurationView.swift
//  Loop
//
//  Created by Guillaume Clédat on 19/06/2025.
//

import Defaults
import Foundation
import Luminare
import SwiftUI

struct StashActionConfigurationView: View {
    @Environment(\.luminareAnimation) private var luminareAnimation

    @Binding private var windowAction: WindowAction
    @Binding private var isPresented: Bool

    @State private var action: WindowAction
    @State private var savedAction: WindowAction
    @State private var currentTab: Tab = .position
    @State private var isDeferringExternalCommit = false

    private enum Tab: LocalizedStringKey, CaseIterable {
        case position = "Position", size = "Unstashed Size"

        var image: Image {
            switch self {
            case .position:
                Image(systemName: "viewfinder")
            case .size:
                Image(systemName: "rectangle.expand.diagonal")
            }
        }
    }

    private var anchors: [CustomWindowActionAnchor] {
        [.topLeft, .none, .topRight,
         .left, .none, .right,
         .bottomLeft, .bottom, .bottomRight]
    }

    private var sizeModes: [CustomWindowActionSizeMode] {
        [.custom, .preserveSize]
    }

    private var actionUnit: CustomWindowActionUnit {
        action.unit ?? .percentage
    }

    private let previewController = PreviewController()
    private let screenSize: CGSize = NSScreen.main?.frame.size ?? NSScreen.screens[0].frame.size

    init(action: Binding<WindowAction>, isPresented: Binding<Bool>) {
        _windowAction = action
        _isPresented = isPresented
        _action = State(initialValue: action.wrappedValue)
        _savedAction = State(initialValue: action.wrappedValue)
    }

    var body: some View {
        LuminareForm {
            ScreenView(isBlurred: action.sizeMode != .custom) {
                ActionPreview(action: action)
            }

            configurationSections()
            actionButtons()
        }
        .onChange(of: action) { _ in
            guard !isDeferringExternalCommit else { return }
            saveFrameEdits()
        }
        .onChange(of: windowAction) { current in
            let updated = current.applyingFrameEdits(from: savedAction, to: action)
            savedAction = current
            if updated != action { action = updated }
        }
    }

    @ViewBuilder
    private func configurationSections() -> some View {
        LuminareSection(outerPadding: 0) {
            LuminareTextField(
                WindowDirection.stash.name,
                text: Binding(get: { action.name ?? "" }, set: { action.name = $0 })
            )
            .luminareFilledStates(.none)
            .luminareBorderedStates(.none)
        }

        LuminareSection(outerPadding: 0) {
            tabPicker()
        }

        LuminareSection(outerPadding: 0) {
            if currentTab == .position {
                positionConfiguration()
            } else {
                sizeConfiguration()
            }
        }
        .animation(luminareAnimation, value: action.unit)
        .onAppear {
            action.fillDefaults()
        }
    }

    private func tabPicker() -> some View {
        LuminarePicker(
            elements: Tab.allCases,
            selection: $currentTab.animation(luminareAnimation),
            columns: 2
        ) { tab in
            HStack(spacing: 6) {
                tab.image
                Text(tab.rawValue)
            }
            .fixedSize()
        }
        .luminareContentSize(hasFixedHeight: true)
        .luminareRoundingBehavior(top: true, bottom: true)
    }

    private func actionButtons() -> some View {
        HStack(spacing: 8) {
            Button("Preview") {}
                .onLongPressGesture(
                    // Allows for a press-and-hold gesture to show the preview
                    minimumDuration: 100.0,
                    maximumDistance: .infinity,
                    pressing: { pressing in
                        if pressing {
                            guard let screen = NSScreen.main else { return }
                            let context = ResizeContext(screen: screen)
                            context.setAction(to: action, parent: nil)
                            previewController.open(context: context)
                        } else {
                            previewController.close()
                        }
                    },
                    perform: {}
                )
                .disabled(action.sizeMode != .custom)

            Button {
                isPresented = false
            } label: {
                Text("Done", comment: "Label for a button that closes a modal window")
            }
        }
        .buttonStyle(.luminare(overrideUseMainStyle: true))
        .luminareCornerRadius(8)
    }

    @ViewBuilder
    private func positionConfiguration() -> some View {
        if action.positionMode ?? .generic == .generic {
            LuminarePicker(
                elements: anchors,
                selection: Binding(
                    get: {
                        action.stashAnchor
                    },
                    set: { newValue in
                        withAnimation(luminareAnimation) {
                            action.anchor = newValue
                        }
                    }
                ),
                columns: 3
            ) { anchor in
                if let action = anchor.iconAction {
                    IconView(action: action)
                }
            }
            .luminareRoundingBehavior(top: true, bottom: true)
        } else {
            LuminareSlider(
                String(localized: "X", comment: "X axis label"),
                value: Binding(
                    get: {
                        action.xPoint ?? 0
                    },
                    set: {
                        action.xPoint = $0
                    }
                ),
                in: actionUnit == .percentage ? 0...100 : 0...Double(screenSize.width),
                sliderStep: actionUnit.setting.sliderStep,
                showSliderTicks: actionUnit.setting.showsSliderTicks,
                format: actionUnit.setting.format,
                clampsUpper: false,
                suffix: actionUnit.setting.symbol,
                onEditingChanged: handleSliderEditingChanged,
                onEditingCommit: commitSliderChanges
            )

            LuminareSlider(
                String(localized: "Y", comment: "Y axis label"),
                value: Binding(
                    get: {
                        action.yPoint ?? 0
                    },
                    set: {
                        action.yPoint = $0
                    }
                ),
                in: actionUnit == .percentage ? 0...100 : 0...Double(screenSize.height),
                sliderStep: actionUnit.setting.sliderStep,
                showSliderTicks: actionUnit.setting.showsSliderTicks,
                format: actionUnit.setting.format,
                clampsUpper: false,
                suffix: actionUnit.setting.symbol,
                onEditingChanged: handleSliderEditingChanged,
                onEditingCommit: commitSliderChanges
            )
        }
    }

    @ViewBuilder
    private func sizeConfiguration() -> some View {
        LuminarePicker(
            elements: sizeModes,
            selection: Binding(
                get: {
                    action.sizeMode ?? .custom
                },
                set: { newValue in
                    withAnimation(luminareAnimation) {
                        action.sizeMode = newValue
                    }
                }
            ),
            columns: 2
        ) { mode in
            VStack(spacing: 4) {
                mode.image
                Text(mode.name)
            }
            .padding(.vertical, 15)
            .compositingGroup()
        }
        .luminareContentSize(hasFixedHeight: true)
        .luminareRoundingBehavior(
            top: true,
            bottom: action.sizeMode != .custom
        )

        if action.sizeMode ?? .custom == .custom {
            LuminareSlider(
                "Width",
                value: Binding(
                    get: {
                        action.width ?? 100
                    },
                    set: {
                        action.width = $0
                    }
                ),
                in: actionUnit == .percentage ? 0...100 : 0...Double(screenSize.width),
                sliderStep: actionUnit.setting.sliderStep,
                showSliderTicks: actionUnit.setting.showsSliderTicks,
                format: actionUnit.setting.format,
                clampsUpper: false,
                suffix: actionUnit.setting.symbol,
                onEditingChanged: handleSliderEditingChanged,
                onEditingCommit: commitSliderChanges
            )

            LuminareSlider(
                "Height",
                value: Binding(
                    get: {
                        action.height ?? 100
                    },
                    set: {
                        action.height = $0
                    }
                ),
                in: actionUnit == .percentage ? 0...100 : 0...Double(screenSize.height),
                sliderStep: actionUnit.setting.sliderStep,
                showSliderTicks: actionUnit.setting.showsSliderTicks,
                format: actionUnit.setting.format,
                clampsUpper: false,
                suffix: actionUnit.setting.symbol,
                onEditingChanged: handleSliderEditingChanged,
                onEditingCommit: commitSliderChanges
            )
        }
    }

    private func handleSliderEditingChanged(_ isEditing: Bool) {
        isDeferringExternalCommit = isEditing
    }

    private func commitSliderChanges() {
        isDeferringExternalCommit = false
        saveFrameEdits()
    }

    private func saveFrameEdits() {
        let current = windowAction
        let updated = current.applyingFrameEdits(from: savedAction, to: action)
        savedAction = updated
        if updated != action { action = updated }
        if updated != current { windowAction = updated }
    }
}
