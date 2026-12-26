//
//  CustomActionConfigurationView.swift
//  Loop
//
//  Created by Kai Azim on 2024-04-27.
//

import Defaults
import Luminare
import SwiftUI

struct CustomActionConfigurationView: View {
    @Environment(\.luminareAnimation) private var luminareAnimation

    @Binding private var windowAction: WindowAction
    @Binding private var isPresented: Bool

    @State private var action: WindowAction
    @State private var savedAction: WindowAction
    @State private var currentTab: Tab = .position
    @State private var isDeferringExternalCommit = false

    private enum Tab: LocalizedStringKey, CaseIterable {
        case position = "Position", size = "Size"

        var image: Image {
            switch self {
            case .position:
                Image(systemName: "viewfinder")
            case .size:
                Image(systemName: "rectangle.expand.diagonal")
            }
        }
    }

    private let placementAppName: String?

    private let anchors: [CustomWindowActionAnchor] = [
        .topLeft, .top, .topRight, .left, .center, .right, .bottomLeft, .bottom, .bottomRight
    ]

    private var actionUnit: CustomWindowActionUnit {
        action.unit ?? .percentage
    }

    private var showMacOSCenterToggle: Bool {
        action.anchor ?? .center == .center || action.anchor == .macOSCenter
    }

    private let previewController = PreviewController()
    private let screenSize: CGSize = NSScreen.main?.frame.size ?? NSScreen.screens[0].frame.size

    init(action: Binding<WindowAction>, isPresented: Binding<Bool>, placementAppName: String? = nil) {
        self.placementAppName = placementAppName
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
        if let placementAppName {
            Text(verbatim: placementAppName)
                .font(.headline)
        } else {
            LuminareSection(outerPadding: 0) {
                LuminareTextField(
                    WindowDirection.custom.name,
                    text: Binding(
                        get: { action.name ?? "" },
                        set: { action.name = $0 }
                    )
                )
                .luminareFilledStates(.none)
                .luminareBorderedStates(.none)
            }
        }

        LuminareSection(outerPadding: 0) {
            tabPicker()
            unitToggle()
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
        .luminareRoundingBehavior(top: true)
    }

    private func unitToggle() -> some View {
        LuminareToggle(String(localized: "Use points", comment: "Toggle in the custom action editor that switches its position and size values between points and percentages of the screen"), isOn: Binding(get: { action.unit == .pixels }, set: { action.unit = $0 ? .pixels : .percentage }))
            .onChange(of: actionUnit) { unit in
                let conform = { (value: Double) in
                    unit.setting.rounded(unit == .percentage ? max(0, min(100, value)) : value)
                }
                action.xPoint = action.xPoint.map(conform)
                action.yPoint = action.yPoint.map(conform)
                action.width = action.width.map(conform)
                action.height = action.height.map(conform)
            }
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
        LuminareToggle(
            "Use coordinates",
            isOn: Binding(
                get: {
                    action.positionMode == .coordinates
                },
                set: { newValue in
                    withAnimation(luminareAnimation) {
                        action.positionMode = newValue ? .coordinates : .generic
                    }
                }
            )
        )

        if action.positionMode ?? .generic == .generic {
            LuminarePicker(
                elements: anchors,
                selection: Binding(
                    get: {
                        // since center/macOS center use the same icon on the picker
                        if action.anchor == .macOSCenter {
                            return .center
                        }

                        return action.anchor ?? .center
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
            .luminareRoundingBehavior(bottom: !showMacOSCenterToggle)

            if showMacOSCenterToggle {
                LuminareToggle(
                    isOn: Binding(
                        get: {
                            action.anchor == .macOSCenter
                        },
                        set: {
                            action.anchor = $0 ? .macOSCenter : .center
                        }
                    )
                ) {
                    if let infoText = action.direction.infoText {
                        HStack(spacing: 6) {
                            Text("Use macOS center", comment: "Toggle to enable macOS-style centering in custom actions")
                            LuminareToolTip(systemImage: "info.circle.fill", text: infoText)
                        }
                    } else {
                        Text("Use macOS center", comment: "Toggle to enable macOS-style centering in custom actions")
                    }
                }
            }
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
        if placementAppName == nil {
            LuminarePicker(
                elements: CustomWindowActionSizeMode.allCases,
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
                columns: 3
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
        }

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
