//
//  PermissionHintController.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-15.
//

import Scribe
import SwiftUI

/// Shows the hint card on a click-through panel covering System Settings' screen.
@available(macOS 26.0, *)
@Loggable
@MainActor
final class PermissionHintController {
    private let viewModel = PermissionHintViewModel()
    private var controller: NSWindowController?
    private var measuringView: NSHostingView<PermissionHintCard>?

    func open(stage: PermissionGuideStage) {
        guard
            let card = stage.hintCard,
            let screen = PermissionHintLayout.screen(containing: stage.detection.mainWindow)
        else {
            close()
            return
        }

        let isOpening = controller == nil
        let panel = controller?.window ?? makePanel()
        if panel.frame != screen.frame {
            panel.setFrame(screen.frame, display: true)
        }

        let size = measuredSize(of: card)

        let bounds = screen.displayBounds
        let origin = PermissionHintLayout.origin(
            for: PermissionHintLayout.placement(for: stage),
            card: size,
            in: bounds,
            isRTL: stage.detection.isRTL
        )
        let frame = CGRect(origin: origin, size: size).offsetBy(dx: -bounds.minX, dy: -bounds.minY)

        viewModel.show(.init(card: card, key: stage.hintKey, frame: frame), animated: !isOpening)

        if isOpening {
            panel.orderFrontRegardless()
            log.ui("Initialized controller")
        }
    }

    func close() {
        guard controller != nil else { return }
        viewModel.hide()
        controller?.window?.orderOut(nil)
        controller?.close()
        controller = nil
        log.ui("Controller closed")
    }

    /// The card's size, measured off-screen so the layout can place it before it's shown.
    private func measuredSize(of card: PermissionHintCard) -> CGSize {
        let view = measuringView ?? NSHostingView(rootView: card)
        if measuringView == nil {
            view.sizingOptions = [.intrinsicContentSize]
            measuringView = view
        }

        view.rootView = card
        view.layoutSubtreeIfNeeded()
        return view.fittingSize
    }

    private func makePanel() -> NSWindow {
        let panel = ActivePanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        controller = .init(window: panel)

        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu

        let hostingView = NSHostingView(rootView: PermissionHintView(viewModel: viewModel))
        hostingView.sizingOptions = []
        hostingView.safeAreaRegions = []
        panel.contentView = hostingView

        return panel
    }
}

@MainActor
final class PermissionHintViewModel: ObservableObject {
    struct Hint: Equatable {
        var card: PermissionHintCard
        /// Changes to this crossfade the card's contents.
        var key: String
        /// In the overlay's coordinates.
        var frame: CGRect
    }

    @Published private(set) var hint: Hint?

    func show(_ hint: Hint, animated: Bool) {
        guard self.hint != hint else { return }

        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            self.hint = hint
        }
    }

    func hide() {
        hint = nil
    }
}

/// Places hint cards beside System Settings' windows and sheets, in Quartz coordinates.
/// Leading and trailing follow System Settings' layout direction, since its buttons move with it. A card that
/// doesn't fit falls back to the opposite side on the same axis, never above or below instead.
enum PermissionHintLayout {
    enum Placement: Equatable {
        /// Centered under the rect.
        case below(CGRect)
        /// Under the rect, with leading edges aligned.
        case belowLeading(CGRect)
        /// Outside the rect's leading edge, with bottom edges aligned.
        case leadingAlignedBottom(CGRect)
        /// Outside the rect's trailing edge, with top edges aligned.
        case trailing(CGRect)
    }

    static let margin: CGFloat = 12
    static let gap: CGFloat = 16
    /// How far a card under a window can slide up over it before flipping above it.
    static let maxOverlap: CGFloat = 24

    static func placement(for stage: PermissionGuideStage) -> Placement {
        let anchor = stage.detection.anchor
        let mainWindow = stage.detection.mainWindow

        switch stage.step {
        case .add, .chooseFromMenu:
            // Centered on the content pane, where the list and its + button are
            let width = min(500, mainWindow.width)
            let x = stage.detection.isRTL ? mainWindow.minX : mainWindow.maxX - width
            return .below(CGRect(x: x, y: mainWindow.minY, width: width, height: mainWindow.height))
        case .selectApp:
            // The app picker is its own window, usually away from the main window
            return .below(anchor)
        case .override:
            // Under the Override System Protections button, at the sheet's bottom leading corner
            return .belowLeading(anchor)
        case .review where stage.isAllowPhase:
            // Beside the Allow button, at the sheet's bottom leading corner
            return .leadingAlignedBottom(anchor)
        case .review:
            let list = SystemSettingsWindowReader.reviewPermissionList(in: anchor)
            return .trailing(CGRect(x: anchor.minX, y: list.minY + 48, width: anchor.width, height: list.height))
        case .authenticate, .chooseApps:
            return .trailing(anchor)
        }
    }

    /// The card's origin, kept within `bounds`.
    static func origin(for placement: Placement, card: CGSize, in bounds: CGRect, isRTL: Bool = false) -> CGPoint {
        func clamped(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: min(max(point.x, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - card.width - margin)),
                y: min(max(point.y, bounds.minY + margin), max(bounds.minY + margin, bounds.maxY - card.height - margin))
            )
        }

        /// Beside the rect on one side, or the other side if it doesn't fit.
        func beside(_ rect: CGRect, y: CGFloat, preferringLeft: Bool) -> CGPoint {
            let left = rect.minX - gap - card.width
            let right = rect.maxX + gap
            let fitsLeft = left >= bounds.minX + margin
            let fitsRight = right + card.width <= bounds.maxX - margin

            if preferringLeft {
                return clamped(CGPoint(x: fitsLeft || !fitsRight ? left : right, y: y))
            }
            return clamped(CGPoint(x: fitsRight || !fitsLeft ? right : left, y: y))
        }

        switch placement {
        case let .below(rect), let .belowLeading(rect):
            let x = switch placement {
            case .below: rect.midX - card.width / 2
            default: isRTL ? rect.maxX - card.width : rect.minX
            }
            let below = min(rect.maxY + gap, bounds.maxY - margin - card.height)
            if below >= rect.maxY - maxOverlap {
                return clamped(CGPoint(x: x, y: below))
            }
            if rect.minY - gap - card.height >= bounds.minY + margin {
                return clamped(CGPoint(x: x, y: rect.minY - gap - card.height))
            }
            return clamped(CGPoint(x: x, y: below))

        case let .leadingAlignedBottom(rect):
            return beside(rect, y: rect.maxY - card.height, preferringLeft: !isRTL)

        case let .trailing(rect):
            return beside(rect, y: rect.minY, preferringLeft: isRTL)
        }
    }

    /// The screen showing most of a rect in Quartz coordinates.
    static func screen(containing rect: CGRect) -> NSScreen? {
        NSScreen.screens.max {
            $0.displayBounds.intersection(rect).size.area < $1.displayBounds.intersection(rect).size.area
        }
    }
}
