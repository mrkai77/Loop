//
//  PermissionHintThumbnails.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import SwiftUI

/// A 1:1 crop of the bottom leading corner of System Settings' app list, so the user knows what to look for
/// wherever the list ends. The + pulses to draw the eye. Every shape in it is symmetric, so it's mirrored
/// as a whole in RTL layouts.
struct PermissionHintListThumbnail: View {
    private let size = PermissionHintCard.thumbnailSize
    private let rowInset: CGFloat = 7

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PermissionHintCard.thumbnailCornerRadius, style: .continuous)

        ZStack(alignment: .topLeading) {
            // The list's last row, with its icon concentric with the thumbnail's corner
            RoundedRectangle(cornerRadius: PermissionHintCard.thumbnailCornerRadius - rowInset, style: .continuous)
                .fill(.quaternary)
                .frame(width: 20, height: 20)
                .offset(x: rowInset, y: rowInset)
            Capsule()
                .fill(.tertiary)
                .frame(width: 34, height: 5)
                .offset(x: rowInset + 28, y: rowInset + 4)
            Capsule()
                .fill(.quaternary)
                .frame(width: 26, height: 4)
                .offset(x: rowInset + 28, y: rowInset + 13)

            Rectangle()
                .fill(.separator)
                .frame(width: size.width, height: 0.5)
                .offset(y: 33)
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 22)
                .modifier(OpacityPulse())
                .offset(y: 34)
            Rectangle()
                .fill(.separator)
                .frame(width: 1, height: 14)
                .offset(x: 24.5, y: 38)
            Image(systemName: "minus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 16, height: 22)
                .offset(x: 28.5, y: 34)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .flipsForRightToLeftLayoutDirection(true)
        .background(.white.opacity(0.07))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
    }
}

private struct OpacityPulse: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDimmed = false

    func body(content: Content) -> some View {
        content
            .opacity(isDimmed ? 0.3 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    isDimmed = true
                }
            }
    }
}

/// A selected row with Loop's icon and name, as in System Settings' + menu or app picker.
/// Like the real selection, it uses the system accent color rather than Loop's.
struct PermissionHintAppRowThumbnail: View {
    private let size = PermissionHintCard.thumbnailSize
    private let inset: CGFloat = 4

    var body: some View {
        let radius = PermissionHintCard.thumbnailCornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(.quaternary).frame(width: 44, height: 6)
                Capsule().fill(.quinary).frame(width: 30, height: 5)
            }
            .padding(.leading, inset + 6)
            .frame(maxHeight: .infinity)

            HStack(spacing: 5) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 14, height: 14)
                Text(Bundle.main.appName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(width: size.width - inset * 2, height: 22)
            .background(Color(nsColor: .controlAccentColor), in: RoundedRectangle(cornerRadius: radius - inset, style: .continuous))
            .padding(inset)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(.white.opacity(0.07))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
    }
}
