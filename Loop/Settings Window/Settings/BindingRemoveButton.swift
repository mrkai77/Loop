//
//  BindingRemoveButton.swift
//  Loop
//
//  Created by Kai Azim on 2026-11-30.
//

import SwiftUI

/// Removes the selected bindings, first asking what happens to other actions that link to them
struct BindingRemoveButton: View {
    @BindingLinks private var linkResolver

    let selection: Set<BindingIdentity>

    @State private var isConfirming = false

    var body: some View {
        Button(String(localized: "Remove", comment: "Used to remove items from a list"), role: .destructive) {
            if linkResolver.hasLinks(to: selection) {
                isConfirming = true
            } else {
                BindingStore.remove(selection, linksToThem: .unlink)
            }
        }
        .disabled(selection.isEmpty)
        .keyboardShortcut(.delete)
        .alert(
            String(localized: "Other actions link to what you’re removing", comment: "Title of the alert shown when removing keybinds, gestures or radial menu actions that other actions link to"),
            isPresented: $isConfirming
        ) {
            Button(String(localized: "Unlink Them", comment: "Button in the alert shown when removing bindings that other actions link to. Keeps those actions, running what they ran as actions of their own")) {
                BindingStore.remove(selection, linksToThem: .unlink)
            }
            .keyboardShortcut(.defaultAction)

            Button(String(localized: "Remove Them Too", comment: "Button in the alert shown when removing bindings that other actions link to. Removes those actions as well"), role: .destructive) {
                BindingStore.remove(selection, linksToThem: .remove)
            }

            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unlink them to keep what they run, or remove them too.", comment: "Message of the alert shown when removing keybinds, gestures or radial menu actions that other actions link to")
        }
    }
}
