//
//  AdvancedConfiguration.swift
//  Loop
//
//  Created by Kai Azim on 2024-04-26.
//

import Combine
import Defaults
import Luminare
import Scribe
import SwiftUI

@Loggable
@MainActor
final class AdvancedConfigurationModel: ObservableObject {
    struct CommandLineToolError {
        let title: String
        let message: String
    }

    @Published private(set) var showResetRadialMenuActionsSuccessIndicator = false
    @Published private(set) var showImportKeybindsSuccessIndicator = false
    @Published private(set) var showExportKeybindsSuccessIndicator = false
    @Published private(set) var showResetKeybindsSuccessIndicator = false

    @Published private(set) var isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published private(set) var isAccessibilityAccessGranted = AccessibilityManager.shared.isGranted
    @Published private(set) var commandLineToolInstallStatus: CommandLineToolStatus = .notInstalled
    @Published private(set) var isCommandLineToolOperationInProgress = false
    @Published private(set) var commandLineToolError: CommandLineToolError?

    private var lowPowerModeCheckerTask: Task<(), Never>?
    private var accessibilityCheckerTask: Task<(), Never>?
    private let commandLineToolInstaller = CommandLineToolInstaller()

    func startTracking() {
        trackLowPowerMode()
        trackAccessibilityStatus()
        refreshCommandLineToolInstallStatus()
    }

    func stopTracking() {
        lowPowerModeCheckerTask?.cancel()
        accessibilityCheckerTask?.cancel()
    }

    private func trackLowPowerMode() {
        lowPowerModeCheckerTask = Task(priority: .background) {
            let notifications = NotificationCenter.default
                .notifications(named: Notification.Name.NSProcessInfoPowerStateDidChange)

            for await info in notifications {
                guard !Task.isCancelled else { break }
                guard let processInfo = info.object as? ProcessInfo else { continue }

                await MainActor.run {
                    isLowPowerModeEnabled = processInfo.isLowPowerModeEnabled
                }
            }
        }
    }

    private func trackAccessibilityStatus() {
        accessibilityCheckerTask = Task(priority: .background) {
            for await status in AccessibilityManager.shared.stream(initial: true) {
                guard !Task.isCancelled else {
                    return
                }

                await MainActor.run {
                    isAccessibilityAccessGranted = status
                }
            }
        }
    }

    /// Prompts the user to import keybinds from a file.
    func importPrompt() {
        Task {
            do {
                try await Migrator.importPrompt {
                    showSuccessIndicator(\.showImportKeybindsSuccessIndicator)
                }
            } catch {
                log.error("Error importing keybinds: \(error)")
            }
        }
    }

    /// Prompts the user to export keybinds to a file.
    func exportPrompt() {
        Task {
            do {
                try await Migrator.exportPrompt {
                    showSuccessIndicator(\.showExportKeybindsSuccessIndicator)
                }
            } catch {
                log.error("Error exporting keybinds: \(error)")
            }
        }
    }

    /// Resets keybinds to default values.
    func resetKeybinds() {
        BindingStore.unlinkBeforeReplacing(with: Keybind.defaults)
        Defaults.reset(.keybinds)
        showSuccessIndicator(\.showResetKeybindsSuccessIndicator)
    }

    func resetRadialMenuActions() {
        BindingStore.unlinkBeforeReplacing(with: RadialMenuBinding.defaults)
        Defaults.reset(.radialMenuActions)
        showSuccessIndicator(\.showResetRadialMenuActionsSuccessIndicator)
    }

    var canPerformCommandLineToolAction: Bool {
        !isCommandLineToolOperationInProgress
    }

    var isCommandLineToolInstalled: Bool {
        commandLineToolInstallStatus == .installedCurrent
    }

    var commandLineToolActionTitle: String {
        switch commandLineToolInstallStatus {
        case .installedStale, .installedMissing, .installedWithoutAdministrator:
            String(localized: "Repair…", comment: "Button on the command-line tool row in Advanced settings that reinstalls the tool. Opens the administrator password prompt.")
        case .installedCurrent:
            String(localized: "Uninstall…", comment: "Button on the command-line tool row in Advanced settings that uninstalls the tool. Opens the administrator password prompt.")
        case .notInstalled:
            String(localized: "Install…", comment: "Button on the command-line tool row in Advanced settings that installs the tool. Opens the administrator password prompt.")
        case .blocked:
            String(localized: "Replace…", comment: "Button on the command-line tool row in Advanced settings that replaces another file at the tool’s path with Loop’s tool. Opens the administrator password prompt.")
        }
    }

    var isShowingCommandLineToolError: Bool {
        get { commandLineToolError != nil }
        set { if !newValue { commandLineToolError = nil } }
    }

    func performCommandLineToolAction() {
        guard !isCommandLineToolOperationInProgress else { return }

        let failureTitle: String
        let operation: () async throws -> ()
        switch commandLineToolInstallStatus {
        case .notInstalled, .blocked:
            failureTitle = String(localized: "The command-line tool couldn’t be installed.", comment: "Title of the alert shown when installing the command-line tool from Advanced settings fails.")
            operation = commandLineToolInstaller.install
        case .installedStale, .installedMissing, .installedWithoutAdministrator:
            failureTitle = String(localized: "The command-line tool couldn’t be repaired.", comment: "Title of the alert shown when repairing the command-line tool from Advanced settings fails.")
            operation = commandLineToolInstaller.install
        case .installedCurrent:
            failureTitle = String(localized: "The command-line tool couldn’t be uninstalled.", comment: "Title of the alert shown when uninstalling the command-line tool from Advanced settings fails.")
            operation = commandLineToolInstaller.uninstall
        }

        isCommandLineToolOperationInProgress = true
        commandLineToolError = nil

        Task {
            defer {
                isCommandLineToolOperationInProgress = false
                refreshCommandLineToolInstallStatus()
            }

            do {
                try await operation()
            } catch is PrivilegedHelperCoordinator.AuthorizationCanceled {
                // The user canceled the password prompt
            } catch is CancellationError {
                return
            } catch {
                log.error("Command-line tool operation failed: \(error.localizedDescription)")
                commandLineToolError = CommandLineToolError(title: failureTitle, message: error.localizedDescription)
            }
        }
    }

    private func showSuccessIndicator(_ keyPath: ReferenceWritableKeyPath<AdvancedConfigurationModel, Bool>) {
        Task {
            withAnimation(.smooth(duration: 0.5)) {
                self[keyPath: keyPath] = true
            }

            try? await Task.sleep(for: .seconds(2))

            withAnimation(.smooth(duration: 0.5)) {
                self[keyPath: keyPath] = false
            }
        }
    }

    func refreshCommandLineToolInstallStatus() {
        do {
            commandLineToolInstallStatus = try CommandLineToolStatus.current()
        } catch {
            log.error("Error checking CLI installation status: \(error.localizedDescription)")
            commandLineToolInstallStatus = .blocked
        }
    }
}

struct AdvancedConfigurationView: View {
    @EnvironmentObject private var windowModel: SettingsWindowManager
    @Environment(\.luminareAnimation) var luminareAnimation
    @Environment(\.luminareSectionHorizontalPadding) private var sectionHorizontalPadding
    @Environment(\.openURL) private var openURL

    @StateObject private var model = AdvancedConfigurationModel()

    @Default(.useSystemWindowManagerWhenAvailable) var useSystemWindowManagerWhenAvailable
    @Default(.ignoreLowPowerMode) var ignoreLowPowerMode
    @Default(.animateWindowResizes) var animateWindowResizes
    @Default(.disableCursorInteraction) var disableCursorInteraction
    @Default(.ignoreFullscreen) var ignoreFullscreen
    @Default(.hapticFeedback) var hapticFeedback
    @Default(.sizeIncrement) var sizeIncrement
    @Default(.enableRadialMenuCustomization) var enableRadialMenuCustomization
    @Default(.screenOrder) var screenOrder

    @State private var isConfirmingResetKeybinds: Bool = false
    @State private var isConfirmingResetRadialMenuActions: Bool = false

    private var showLowPowerModeWarning: Bool {
        animateWindowResizes && !ignoreLowPowerMode && model.isLowPowerModeEnabled
    }

    /// The preference only takes effect where the macOS window manager integration is available
    private var isSystemWindowManagerIntegrated: Bool {
        if #available(macOS 15, *) {
            useSystemWindowManagerWhenAvailable
        } else {
            false
        }
    }

    var body: some View {
        LuminareForm {
            generalSection
            radialMenuSection
            keybindsSection
            permissionsSection
                .onAppear(perform: model.startTracking)
                .onDisappear(perform: model.stopTracking)
                // Removing a conflicting file usually happens in another app, so check again on coming back
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshCommandLineToolInstallStatus()
                }
            commandLineToolSection
        }
        .animation(luminareAnimation, value: enableRadialMenuCustomization)
        .animation(luminareAnimation, value: useSystemWindowManagerWhenAvailable)
        .alert(
            model.commandLineToolError?.title ?? "",
            isPresented: $model.isShowingCommandLineToolError,
            presenting: model.commandLineToolError
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
    }

    private var generalSection: some View {
        LuminareSection {
            if #available(macOS 15.0, *) {
                LuminareToggle("Integrate with macOS window manager", isOn: $useSystemWindowManagerWhenAvailable)
            }

            // The macOS window manager's own animation setting applies instead
            if !isSystemWindowManagerIntegrated {
                LuminareToggle(isOn: $animateWindowResizes) {
                    HStack(spacing: 6) {
                        Text("Animate window resizing")
                        if showLowPowerModeWarning {
                            LuminareToolTip(
                                systemImage: "exclamationmark.triangle.fill",
                                text: Text("To save power, window animations are unavailable in Low Power Mode."),
                                buttonTitle: Text("Open Battery Settings", comment: "Button in the tooltip explaining that window animations are off in Low Power Mode, which opens the Battery pane of System Settings")
                            ) {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.battery") {
                                    openURL(url)
                                }
                            }
                        }
                    }
                    .animation(luminareAnimation, value: showLowPowerModeWarning)
                }
            }

            LuminareToggle(
                "Select actions with cursor",
                isOn: Binding(
                    get: { !disableCursorInteraction },
                    set: { disableCursorInteraction = !$0 }
                )
            )
            LuminareToggle("Ignore full-screen windows", isOn: $ignoreFullscreen)
            LuminareToggle("Haptic feedback", isOn: $hapticFeedback)

            LuminarePickerMenu(
                "Next/previous screen order",
                selection: $screenOrder,
                items: ScreenOrder.allCases
            ) { order in
                Text("\(order.image) \(Text(order.name))")
            }

            LuminareSlider(
                "Size increment",
                value: $sizeIncrement.doubleBinding,
                in: 5...50,
                sliderStep: SettingUnit.points.sliderStep,
                showSliderTicks: SettingUnit.points.showsSliderTicks,
                format: SettingUnit.points.format,
                clampsUpper: false,
                suffix: SettingUnit.points.symbol
            )
        }
    }

    private var radialMenuSection: some View {
        LuminareSection(String(localized: "Radial Menu", comment: "Section header shown in settings")) {
            LuminareToggle(isOn: $enableRadialMenuCustomization) {
                HStack {
                    Text("Customize actions")

                    if enableRadialMenuCustomization {
                        Button {
                            windowModel.currentTab = .radialMenu
                        } label: {
                            Image(systemName: "arrow.up.right.square.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if enableRadialMenuCustomization {
                Button(role: .destructive) {
                    isConfirmingResetRadialMenuActions = true
                } label: {
                    HStack {
                        Text("Reset radial menu actions…")

                        if model.showResetRadialMenuActionsSuccessIndicator {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                                .bold()
                        }
                    }
                }
                .luminareRoundingBehavior(bottom: true)
                .alert("Reset radial menu actions?", isPresented: $isConfirmingResetRadialMenuActions) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset", role: .destructive, action: model.resetRadialMenuActions)
                } message: {
                    Text("This resets all radial menu actions to their defaults.")
                }
            }
        }
    }

    private var keybindsSection: some View {
        LuminareSection(String(localized: "Keybinds", comment: "Section header shown in settings")) {
            LuminareButtonRow {
                Button(action: model.importPrompt) {
                    HStack {
                        Text("Import…")

                        if model.showImportKeybindsSuccessIndicator {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                                .bold()
                        }
                    }
                }

                Button(action: model.exportPrompt) {
                    HStack {
                        Text("Export…")

                        if model.showExportKeybindsSuccessIndicator {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                                .bold()
                        }
                    }
                }

                Button(role: .destructive) {
                    isConfirmingResetKeybinds = true
                } label: {
                    HStack {
                        Text("Reset…")

                        if model.showResetKeybindsSuccessIndicator {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.green)
                                .bold()
                        }
                    }
                }
                .alert("Reset keybinds?", isPresented: $isConfirmingResetKeybinds) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset", role: .destructive, action: model.resetKeybinds)
                } message: {
                    Text("This resets all keybinds to their defaults.")
                }
            }
            .luminareRoundingBehavior(top: true, bottom: true)
        }
    }

    private var permissionsSection: some View {
        LuminareSection(String(localized: "Permissions", comment: "Section header shown in settings")) {
            accessibilityComponent()
        }
        .animation(luminareAnimation, value: model.isAccessibilityAccessGranted)
    }

    private var commandLineToolSection: some View {
        LuminareSection(String(localized: "Command-Line Tool", comment: "Section header in Advanced settings.")) {
            LuminareCompose {
                Button {
                    model.performCommandLineToolAction()
                } label: {
                    Text(model.commandLineToolActionTitle)
                        .padding(.horizontal, sectionHorizontalPadding)
                }
                .luminareRoundingBehavior(top: true, bottom: true)
                .luminareContentSize(contentMode: .fit, hasFixedHeight: true)
                .luminareComposeIgnoreSafeArea(edges: .trailing)
                .disabled(!model.canPerformCommandLineToolAction)
                .geometryGroupIfAvailable()
            } label: {
                HStack {
                    if model.isCommandLineToolInstalled {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                    }

                    HStack(spacing: 6) {
                        Text("`loop` command", comment: "Label of the command-line tool row in Advanced settings. `loop` is the command’s name, so it isn’t translated.")
                        if let warning = model.commandLineToolInstallStatus.settingsWarning {
                            LuminareToolTip(systemImage: "exclamationmark.triangle.fill", text: Text(warning))
                        }
                    }
                }
            }
        }
        .animation(luminareAnimation, value: model.commandLineToolInstallStatus)
    }

    private func accessibilityComponent() -> some View {
        LuminareButton {
            HStack {
                if model.isAccessibilityAccessGranted {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }

                // macOS 27 renamed the Accessibility privacy pane to Device Control and Data Access,
                // and macOS 27.3 moved the permission into System & App Protection Override
                if #available(macOS 27.3, *) {
                    Text("System & App Protection Override", comment: "Name of the privacy pane in macOS 27.3 and later, shown as a permission in settings")
                } else if #available(macOS 27, *) {
                    Text("Device Control and Data Access", comment: "Name of the privacy pane in macOS 27 before 27.3, shown as a permission in settings")
                } else {
                    Text("Accessibility access", comment: "Name of the privacy pane in macOS 26 and earlier, shown as a permission in settings")
                }
            }
        } content: {
            Text("Request…", comment: "Button to request accessibility access")
        } action: {
            AccessibilityManager.requestAccess()
        }
        .disabled(model.isAccessibilityAccessGranted)
    }
}

private extension View {
    /// `geometryGroup()` requires macOS 14
    @ViewBuilder
    func geometryGroupIfAvailable() -> some View {
        if #available(macOS 14.0, *) {
            geometryGroup()
        } else {
            self
        }
    }
}
