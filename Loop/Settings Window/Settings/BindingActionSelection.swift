//
//  BindingActionSelection.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-23.
//

import Defaults
import Luminare
import SwiftUI

/// The action picker button of a keybind, gesture, radial menu action or cycle step, with its info, link and editors
struct BindingActionSelection: View {
    @Environment(\.luminareAnimationFast) private var animationFast
    @BindingLinks private var linkResolver

    @Binding var target: BindingTarget
    let owner: BindingIdentity?
    let help: LocalizedStringKey
    /// A gesture that opens the radial menu shows it here, but can't change it
    var opensRadialMenu = false

    @State private var isActionPickerPresented = false
    @State private var directionToConfirm: WindowDirection?
    @State private var isConfiguringCustom = false
    @State private var isConfiguringCycle = false

    private var editableAction: Binding<WindowAction> {
        Binding(
            get: {
                let resolver = BindingLinkResolver.current
                let storedTarget = owner.flatMap(resolver.target(of:)) ?? target
                return storedTarget.editableAction(with: resolver) ?? WindowAction(.noAction)
            },
            set: { action in
                if let owner {
                    BindingStore.saveEdited(action, for: owner)
                } else if let current = target.editableAction(with: linkResolver),
                          action.id == current.id, action.direction == current.direction {
                    target.saveEdited(action)
                }
            }
        )
    }

    private var pickerSelection: Binding<ActionPickerView.Item> {
        Binding(
            get: { target.pickerItem(with: linkResolver) },
            set: { item in
                guard !opensRadialMenu else { return }
                if case let .direction(direction) = item,
                   BindingLinkResolver.current.wouldUnlinkCycleSteps(picking: direction, for: target, owner: owner) {
                    directionToConfirm = direction
                } else {
                    pick(item)
                }
            }
        )
    }

    private var isConfirmingUnlink: Binding<Bool> {
        Binding(
            get: { directionToConfirm != nil },
            set: { if !$0 { directionToConfirm = nil } }
        )
    }

    private func pick(_ item: ActionPickerView.Item) {
        guard !opensRadialMenu, let direction = target.pick(item, owner: owner) else { return }
        isConfiguringCustom = direction.isCustomizable
        isConfiguringCycle = direction == .cycle
    }

    var body: some View {
        actionIndicator
            .luminarePopover(
                isPresented: $isActionPickerPresented,
                arrowEdge: .top,
                attachmentAnchor: .topLeading,
                shouldHideAnchor: true,
                shouldAnimate: false
            ) {
                ActionPickerView(selection: pickerSelection, owner: owner)
                    .frame(width: 300, height: 300)
            }
            .alert(
                String(localized: "A cycle step links to the action you’re changing.", comment: "Title of the alert shown before changing an action in a way that unlinks one or more cycle steps"),
                isPresented: isConfirmingUnlink,
                presenting: directionToConfirm
            ) { direction in
                Button("Unlink") { pick(.direction(direction)) }
                    .keyboardShortcut(.defaultAction)

                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Unlinking keeps the current action in each affected step.", comment: "Message of the alert shown before a change that unlinks cycle steps")
            }
            .onChange(of: isActionPickerPresented) { _ in
                if !isActionPickerPresented {
                    PickerListEventMonitorManager.shared.removeAllMonitors()
                }
            }
            .onChange(of: opensRadialMenu) { opens in
                guard opens else { return }
                isActionPickerPresented = false
                directionToConfirm = nil
            }
    }

    private var actionIndicator: some View {
        let action = target.resolvedAction(with: linkResolver)
        let actionToEdit = target.editableAction(with: linkResolver)

        return HStack(spacing: 2) {
            Button {
                isActionPickerPresented.toggle()
            } label: {
                BindingActionLabel(action: action, link: target.link, opensRadialMenu: opensRadialMenu)
                    // Keeps a truncated name against the leading edge
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            .luminareContentSize(contentMode: .fit, hasFixedHeight: true, isCompressible: true)
            .luminareRoundingBehavior(top: true, bottom: true)
            .luminareFilledStates([.hovering, .pressed])
            .luminareBorderedStates(.hovering)
            .luminareMinHeight(24)
            .help(help)
            .disabled(opensRadialMenu)
            .allowsHitTesting(!opensRadialMenu)
            .padding(.leading, -4)

            HStack(spacing: 4) {
                if let info = action?.direction.infoText {
                    LuminareToolTip(systemImage: "info.circle.fill", text: info, trigger: .click)
                        .transition(.opacity)
                }

                if let link = target.link {
                    BindingLinkBadge(kind: link.kind) { target.unlink(with: linkResolver) }
                        .transition(.opacity)
                }

                Group {
                    if let actionToEdit, actionToEdit.direction.isCustomizable {
                        Button {
                            isConfiguringCustom = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .buttonStyle(.luminareIcon(isActive: isConfiguringCustom))
                        .luminareModal(isPresented: $isConfiguringCustom) {
                            BindingActionEditor(action: editableAction, isPresented: $isConfiguringCustom, owner: owner, initialAction: actionToEdit)
                                .frame(width: 400)
                        }
                        .luminareModalCornerRadius(24)
                        .help("Customize this action’s custom frame.")
                        .transition(.opacity)
                    }

                    if let actionToEdit, actionToEdit.direction == .cycle {
                        Button {
                            isConfiguringCycle = true
                        } label: {
                            Image(systemName: "repeat")
                        }
                        .buttonStyle(.luminareIcon(isActive: isConfiguringCycle))
                        .luminareModal(isPresented: $isConfiguringCycle) {
                            BindingActionEditor(action: editableAction, isPresented: $isConfiguringCycle, owner: owner, initialAction: actionToEdit)
                                .frame(width: 400)
                        }
                        .luminareModalCornerRadius(24)
                        .help("Customize what this action cycles through.")
                        .transition(.opacity)
                    }
                }
                .font(.title3)
            }
        }
        .animation(animationFast, value: action?.direction)
        .animation(animationFast, value: target.link)
    }
}

private struct BindingActionEditor: View {
    @BindingLinks private var linkResolver
    @Binding var action: WindowAction
    @Binding var isPresented: Bool
    let owner: BindingIdentity?
    let initialAction: WindowAction

    private var isCurrent: Bool {
        let current: WindowAction? = if let owner {
            linkResolver.target(of: owner)?.editableAction(with: linkResolver)
        } else {
            action
        }
        return current?.id == initialAction.id && current?.direction == initialAction.direction
    }

    var body: some View {
        Group {
            if isCurrent {
                switch initialAction.direction {
                case .custom: CustomActionConfigurationView(action: $action, isPresented: $isPresented)
                case .stash: StashActionConfigurationView(action: $action, isPresented: $isPresented)
                case .cycle: CycleActionConfigurationView(action: $action, isPresented: $isPresented)
                default: EmptyView()
                }
            }
        }
        .onChange(of: isCurrent) { if !$0 { isPresented = false } }
    }
}

/// An action's icon and name, the radial menu, or what a broken link is missing
private struct BindingActionLabel: View {
    let action: WindowAction?
    let link: BindingLink?
    let opensRadialMenu: Bool

    var body: some View {
        HStack(spacing: 8) {
            if opensRadialMenu {
                Image(.loop)
                    .frame(width: 18)

                Text(String(localized: "Radial Menu", comment: "Label shown for a gesture configured to open the radial menu"))
                    .fontWeight(.regular)
                    .lineLimit(1)
            } else if let action {
                IconView(action: action)

                Text(action.getName())
                    .fontWeight(.regular)
                    .lineLimit(1)
            } else {
                Image(systemName: "bolt.horizontal.fill")
                    .foregroundStyle(.secondary)

                Text(missingLinkTitle)
                    .fontWeight(.regular)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var missingLinkTitle: String {
        switch link?.kind {
        case .keybind, nil: String(localized: "Linked keybind not found")
        case .gesture: String(localized: "Linked gesture not found", comment: "Shown for an action that links to a gesture that was removed")
        case .radialMenu: String(localized: "Linked radial menu action not found", comment: "Shown for an action that links to a radial menu action that was removed")
        }
    }
}

/// The only way to unlink, as picking an action changes the linked binding
private struct BindingLinkBadge: View {
    let kind: LoopBindingKind
    let unlink: () -> ()

    var body: some View {
        LuminareToolTip(systemImage: "link", arrowEdge: .top, trigger: .click) {
            LuminareToolTipPrompt(Text(help), buttonTitle: unlinkTitle, action: unlink)
        }
        .accessibilityAction(named: unlinkTitle, unlink)
    }

    private var unlinkTitle: Text {
        Text("Unlink", comment: "Button in the popover of a keybind, gesture or radial menu action that links to another, which unlinks it and keeps its action as its own")
    }

    private var help: String {
        switch kind {
        case .keybind:
            String(localized: "Linked to a keybind. Changes apply to both.", comment: "A tooltip on a gesture or radial menu action that links to a keybind, explaining that changes to its action also change the keybind, so “both” means this binding and the keybind.")
        case .gesture:
            String(localized: "Linked to a gesture. Changes apply to both.", comment: "A tooltip on a keybind, gesture or radial menu action that links to a gesture, explaining that changes to its action also change the gesture, so “both” means this binding and the gesture.")
        case .radialMenu:
            String(localized: "Linked to a radial menu action. Changes apply to both.", comment: "A tooltip on a keybind, gesture or radial menu action that links to a radial menu action, explaining that changes to its action also change the radial menu action, so “both” means this binding and the radial menu action.")
        }
    }
}

// MARK: - Resolver

/// The bindings in settings, redrawing the view when they change
@MainActor
@propertyWrapper
struct BindingLinks: DynamicProperty {
    @Default(.keybinds) private var keybinds
    @Default(.gestures) private var gestures
    @Default(.radialMenuActions) private var radialMenuActions
    @Default(.enableRadialMenuCustomization) private var enableRadialMenuCustomization

    init() {}

    var wrappedValue: BindingLinkResolver {
        BindingLinkResolver(
            keybinds: keybinds,
            gestures: gestures,
            radialMenuActions: enableRadialMenuCustomization ? radialMenuActions : RadialMenuBinding.defaults,
            savedRadialMenuActions: radialMenuActions
        )
    }
}
