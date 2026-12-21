//
//  AutoStartTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

import Foundation
@testable import Loop
import Testing

struct AutoStartTests {
    @Test(arguments: [ENOENT, ECONNREFUSED])
    func startsOrWaitsWhenNothingIsListening(code: Int32) {
        #expect(AutoStartPolicy.action(errno: code, noLaunch: false, otherInstanceRunning: false) == .open)
        #expect(AutoStartPolicy.action(errno: code, noLaunch: false, otherInstanceRunning: true) == .wait)
        #expect(AutoStartPolicy.action(errno: code, noLaunch: true, otherInstanceRunning: false) == .fail)
        #expect(AutoStartPolicy.action(errno: code, noLaunch: true, otherInstanceRunning: true) == .fail)
    }

    @Test(arguments: [EACCES, EINTR, ETIMEDOUT, EINVAL])
    func unrelatedConnectionErrorsFailImmediately(code: Int32) {
        #expect(AutoStartPolicy.action(errno: code, noLaunch: false, otherInstanceRunning: false) == .fail)
        #expect(AutoStartPolicy.action(errno: code, noLaunch: false, otherInstanceRunning: true) == .fail)
    }

    @Test func retryDeadline() {
        let deadline = AutoStartPolicy.deadline(start: 100)
        #expect(deadline == 110)
        #expect(AutoStartPolicy.retryDelay(now: 100, deadline: deadline) == 0.1)
        #expect(AutoStartPolicy.retryDelay(now: 109, deadline: deadline) == 0.1)
        #expect(AutoStartPolicy.retryDelay(now: 109.9375, deadline: deadline) == 0.0625)
        #expect(AutoStartPolicy.retryDelay(now: 110, deadline: deadline) == nil)
        #expect(AutoStartPolicy.retryDelay(now: 111, deadline: deadline) == nil)
    }
}
