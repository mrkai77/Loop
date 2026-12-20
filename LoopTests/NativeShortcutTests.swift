//
//  NativeShortcutTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

import CoreGraphics
@testable import Loop
import Testing

struct NativeShortcutTests {
    @Test func nativeDesktopShortcutBypassesKeybindHandling() throws {
        let trigger = KeybindTrigger(
            openCallback: { _, _ in Issue.record("Synthetic shortcut opened Loop") },
            closeCallback: { _ in Issue.record("Synthetic shortcut closed Loop") },
            inputInterruptedCallback: { Issue.record("Synthetic shortcut interrupted input") },
            checkIfLoopOpen: {
                Issue.record("Synthetic shortcut reached keybind handling")
                return false
            },
            checkIfLoopHasNoWindow: { false },
            checkIfOpeningFromKeybind: { false }
        )
        let events = try #require(DockWindowMover.nativeShortcutEvents(key: .kVK_RightArrow, flags: .maskControl))
        #expect(events.down.type == .keyDown)
        #expect(events.up.type == .keyUp)

        for event in [events.down, events.up] {
            #expect(event.isPostedByLoop)
            #expect(trigger.handle(event) == .forward)
            #expect(trigger.effectiveEventFlags.isEmpty)
            #expect(event.flags == .maskControl)
            #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(CGKeyCode.kVK_RightArrow))
        }
    }
}
