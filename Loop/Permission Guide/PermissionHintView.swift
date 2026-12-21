//
//  PermissionHintView.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import SwiftUI

/// The hint card on its overlay. Its position springs, so following a dragged window stays smooth, and it
/// keeps one glass ID, so the glass morphs from one step's card into the next.
@available(macOS 26.0, *)
struct PermissionHintView: View {
    @ObservedObject var viewModel: PermissionHintViewModel
    @Namespace private var namespace

    var body: some View {
        GlassEffectContainer {
            ZStack(alignment: .topLeading) {
                if let hint = viewModel.hint {
                    card(hint)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: viewModel.hint)
    }

    private func card(_ hint: PermissionHintViewModel.Hint) -> some View {
        let shape = RoundedRectangle(cornerRadius: hint.card.cornerRadius, style: .continuous)

        return ZStack(alignment: .topLeading) {
            hint.card
                .id(hint.key)
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(.smooth(duration: 0.25).delay(0.08)),
                        removal: .opacity.animation(.smooth(duration: 0.12))
                    )
                )
        }
        .frame(width: hint.frame.width, height: hint.frame.height, alignment: .topLeading)
        .glassEffect(.regular, in: shape)
        .glassEffectID("hint", in: namespace)
        .background {
            PermissionHintShadow(shape: shape)
        }
        .offset(x: hint.frame.minX, y: hint.frame.minY)
    }
}

/// A hint for the current step: a title, a subtitle, and optionally a thumbnail of what to look for.
struct PermissionHintCard: View, nonisolated Equatable {
    enum Thumbnail {
        case list
        case appRow
    }

    static let padding: CGFloat = 12
    static let thumbnailSize = CGSize(width: 80, height: 56)
    static let thumbnailCornerRadius: CGFloat = 12
    /// How far `PermissionHintShadow` reaches past a card.
    static let shadowReach: CGFloat = 40

    var title: LocalizedStringResource
    var subtitle: LocalizedStringResource?
    var width: CGFloat
    var thumbnail: Thumbnail?
    /// System Settings' layout direction, which thumbnails mirror. The text follows Loop's.
    var settingsLayoutDirection: LayoutDirection = .leftToRight

    /// Concentric with the thumbnail when there is one.
    var cornerRadius: CGFloat {
        thumbnail == nil ? 14 : Self.thumbnailCornerRadius + Self.padding
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            switch thumbnail {
            case .list:
                PermissionHintListThumbnail()
                    .environment(\.layoutDirection, settingsLayoutDirection)
            case .appRow:
                PermissionHintAppRowThumbnail()
                    .environment(\.layoutDirection, settingsLayoutDirection)
            case nil:
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Self.padding)
        .frame(width: width)
    }
}

/// A window-like shadow drawn around a shape, with the inside masked out so it doesn't darken the glass above it.
/// Hint cards draw their own, since they share one overlay window that can't have a shadow of its own.
struct PermissionHintShadow<S: Shape>: View {
    let shape: S

    var body: some View {
        shape
            .fill(.black)
            .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            .mask {
                ZStack {
                    Rectangle()
                        .padding(-PermissionHintCard.shadowReach)
                    shape
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

extension PermissionGuideStage {
    /// Changes to this crossfade the hint card's contents, while anything else (like the window moving)
    /// updates it in place.
    var hintKey: String {
        isAllowPhase ? "\(step.rawValue)-allow" : step.rawValue
    }

    /// The hint card for this stage, if it has one.
    var hintCard: PermissionHintCard? {
        let app = Bundle.main.appName
        let layoutDirection: LayoutDirection = detection.isRTL ? .rightToLeft : .leftToRight

        switch step {
        case .add:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Add Title", defaultValue: "Click the Add button (+) below the list", comment: "Permission guide hint shown under System Settings, telling the user to click the + button below the app list"),
                subtitle: LocalizedStringResource("Permission Guide: Add Subtitle", defaultValue: "Then choose \(app) from the menu.", comment: "Permission guide hint under the title telling the user to click +"),
                width: 420,
                thumbnail: .list,
                settingsLayoutDirection: layoutDirection
            )
        case .chooseFromMenu:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Choose From Menu Title", defaultValue: "Choose \(app)", comment: "Permission guide hint shown while System Settings' + menu is open"),
                subtitle: LocalizedStringResource("Permission Guide: Choose From Menu Subtitle", defaultValue: "Under Recently Requested", comment: "Permission guide hint: where the app is in System Settings' + menu"),
                width: 420,
                thumbnail: .appRow,
                settingsLayoutDirection: layoutDirection
            )
        case .selectApp:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Select App Title", defaultValue: "Choose \(app), then click Add", comment: "Permission guide hint shown while System Settings' app picker is open. Use the button name exactly as macOS shows it"),
                subtitle: LocalizedStringResource("Permission Guide: Select App Subtitle", defaultValue: "In your Applications folder", comment: "Permission guide hint: where to find the app in the app picker"),
                width: 420,
                thumbnail: .appRow,
                settingsLayoutDirection: layoutDirection
            )
        case .override:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Override Title", defaultValue: "Click Override System Protections", comment: "Permission guide hint for the sheet that offers Override System Protections or Choose Apps. Use the button name exactly as macOS shows it"),
                subtitle: LocalizedStringResource("Permission Guide: Override Subtitle", defaultValue: "\(app) moves windows in every app, so it needs access to all of them.", comment: "Permission guide hint explaining why the app needs every app rather than chosen apps"),
                width: 300
            )
        case .review where isAllowPhase:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Allow Title", defaultValue: "Then click Allow System & App Protection Override", comment: "Permission guide hint shown beside the Allow button of the permission review sheet. Use the button name exactly as macOS shows it"),
                subtitle: LocalizedStringResource("Permission Guide: Allow Subtitle", defaultValue: "macOS then asks for your password or Touch ID.", comment: "Permission guide hint: what happens after clicking Allow"),
                width: 300
            )
        case .review:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Review Title", defaultValue: "Click OK on each permission", comment: "Permission guide hint for the sheet that lists every permission with an OK button"),
                subtitle: LocalizedStringResource("Permission Guide: Review Subtitle", defaultValue: "macOS lists everything this permission could allow, but \(app) only uses it to manage your windows and respond to your shortcuts.", comment: "Permission guide hint reassuring the user about the permission review sheet"),
                width: 300
            )
        case .authenticate:
            return nil
        case .chooseApps:
            return PermissionHintCard(
                title: LocalizedStringResource("Permission Guide: Choose Apps Title", defaultValue: "Click Cancel", comment: "Permission guide hint when the user picked Choose Apps instead of Override System Protections"),
                subtitle: LocalizedStringResource("Permission Guide: Choose Apps Subtitle", defaultValue: "\(app) needs access to every app, not just a few. Then click Override System Protections.", comment: "Permission guide hint explaining how to get back on track from the Choose Apps list"),
                width: 300
            )
        }
    }
}
