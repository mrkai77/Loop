import AppKit
@testable import Loop
import Testing

@MainActor
struct AutomaticUpdateTests {
    /// Simulate visible windows without putting test UI on screen.
    private final class VisibleWindow: NSWindow {
        override var isVisible: Bool { true }
    }

    @Test func idleWithNoVisibleWindows() {
        let hidden = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)

        #expect(Updater.canInstallAutomatically(isActive: false, windows: []))
        #expect(Updater.canInstallAutomatically(isActive: false, windows: [hidden]))
    }

    @Test func idleWithOnlyMenuBarItems() {
        let item = VisibleWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        item.level = .statusBar

        #expect(Updater.canInstallAutomatically(isActive: false, windows: [item]))
        #expect(!Updater.canInstallAutomatically(isActive: true, windows: [item]))
    }

    @Test func visibleWindowAlongsideMenuBarItem() {
        let item = VisibleWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        item.level = .statusBar
        let settings = VisibleWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)

        #expect(!Updater.canInstallAutomatically(isActive: false, windows: [item, settings]))
        settings.level = .statusBar
        #expect(!Updater.canInstallAutomatically(isActive: false, windows: [settings]))
    }

    @Test func visibleOverlayBlocksInstallationEvenWithoutKeyboardFocus() {
        let overlay = VisibleWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        overlay.level = .screenSaver

        #expect(!Updater.canInstallAutomatically(isActive: false, windows: [overlay]))
    }
}
