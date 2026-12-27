//
//  InitialWindowPlacementConfigurationView.swift
//  Loop
//

import Defaults
import Luminare
import SwiftUI

struct InitialWindowPlacementConfigurationView: View {
    @Default(.initialWindowFrames) private var frames
    @State private var selectedIDs = Set<String>()
    @State private var pickingID: String?
    @State private var editingID: String?
    @State private var draft = WindowAction(.custom)
    @State private var pickerError: String?

    private var appIDs: [String] {
        frames.keys.map { (id: $0, name: appName($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.id)
    }

    var body: some View {
        LuminareForm {
            LuminareSection {
                LuminareButtonRow {
                    Button("Add") { chooseApp() }

                    Button("Remove", role: .destructive) {
                        frames = frames.filter { !selectedIDs.contains($0.key) }
                        selectedIDs.removeAll()
                    }
                    .disabled(selectedIDs.isEmpty)
                    .keyboardShortcut(.delete)
                }
                .luminareRoundingBehavior(top: true)

                LuminareList(items: .constant(appIDs), selection: $selectedIDs, id: \.self) { item in
                    let id = item.wrappedValue
                    if let action = frames[id] {
                        row(for: id, action: action)
                            .moveDisabled(true)
                    }
                } emptyView: {
                    VStack {
                        Text("No configured apps")
                            .font(.title3)
                        Text("Click “Add” to add an app")
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                    .padding()
                }
                .luminareRoundingBehavior(bottom: true)
            }

            if let pickerError {
                Text(verbatim: pickerError)
                    .foregroundStyle(.secondary)
            }
        }
        .background {
            if let editingID {
                Color.clear
                    .luminareModal(isPresented: isEditing) {
                        CustomActionConfigurationView(
                            action: $draft,
                            // Done saves the draft. Dismissing the surrounding modal leaves the rule alone.
                            isPresented: Binding(
                                get: { self.editingID != nil },
                                set: { presented in
                                    guard !presented else { return }
                                    save(draft, for: editingID)
                                    self.editingID = nil
                                }
                            ),
                            placementAppName: appName(editingID)
                        )
                        .frame(width: 400)
                    }
                    .luminareModalCornerRadius(24)
            }
        }
    }

    private func row(for id: String, action: WindowAction) -> some View {
        HStack(spacing: 8) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "app")
                    .frame(width: 24, height: 24)
            }

            Text(verbatim: appName(id))
                .lineLimit(1)
            Spacer()

            Button {
                pickingID = id
            } label: {
                HStack(spacing: 6) {
                    IconView(action: action)
                    Text(action.getName())
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(.horizontal, 6)
            }
            .luminareContentSize(contentMode: .fit, hasFixedHeight: true)
            .luminareRoundingBehavior(top: true, bottom: true)
            .luminareMinHeight(24)
            .luminarePopover(
                isPresented: Binding(
                    get: { pickingID == id },
                    set: { if !$0 { pickingID = nil } }
                ),
                arrowEdge: .top,
                shouldAnimate: false
            ) {
                actionPicker(for: id)
            }

            if action.direction == .custom {
                Button {
                    pick(.custom, for: id)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.luminareIcon(isActive: editingID == id))
                .accessibilityLabel("Edit placement")
                .help("Edit placement")
            }
        }
        .padding(.horizontal, 12)
    }

    private var isEditing: Binding<Bool> {
        Binding(
            get: { editingID != nil },
            set: { if !$0 { editingID = nil } }
        )
    }

    private func actionPicker(for id: String) -> some View {
        ActionPickerView(placement: Binding(
            get: { frames[id]?.direction ?? .noAction },
            set: { pick($0, for: id) }
        ))
        .frame(width: 300, height: 300)
        .onDisappear {
            PickerListEventMonitorManager.shared.removeAllMonitors()
        }
    }

    private func pick(_ direction: WindowDirection, for id: String) {
        guard var action = frames[id] else { return }
        action.pick(direction)
        if direction == .custom {
            action.sizeMode = .custom
            draft = action
            editingID = id
        } else {
            save(action, for: id)
        }
    }

    private func save(_ action: WindowAction, for id: String) {
        frames[id] = action
        selectedIDs = [id]
    }

    private func appName(_ id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return id
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        pickerError = nil
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        guard let id = Bundle(url: url)?.bundleIdentifier else {
            pickerError = String(localized: "This app has no bundle identifier.")
            return
        }
        guard InitialWindowFrames.allowsPlacement(bundleID: id, url: url) else {
            pickerError = String(localized: "Loop skips window placement for this app.")
            return
        }
        // Keep new rows inactive until the user picks an action, and preserve existing rules.
        if frames[id] == nil {
            frames[id] = WindowAction(.noAction)
        }
        selectedIDs = [id]
    }
}
