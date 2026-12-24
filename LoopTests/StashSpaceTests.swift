//
//  StashSpaceTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

@testable import Loop
import Testing

struct StashSpaceTests {
    @Test func windowsOnDifferentSpacesDoNotMatch() {
        #expect(!StashSpaceMatcher.matches([1], 2))
    }

    @Test func windowsOnSameSpaceMatch() {
        #expect(StashSpaceMatcher.matches([2], 2))
    }

    @Test func windowsOnAllDesktopsMatchEachOfTheirSpaces() {
        #expect(StashSpaceMatcher.matches([1, 2, 3], 2))
        #expect(StashSpaceMatcher.shareSpace([1, 2, 3], [3]))
        #expect(!StashSpaceMatcher.shareSpace([1, 2], [3]))
    }

    @Test func unknownSpaceFallsBackToMatching() {
        #expect(StashSpaceMatcher.matches([], 2))
        #expect(StashSpaceMatcher.matches([2], nil))
        #expect(StashSpaceMatcher.matches([], nil))
        #expect(StashSpaceMatcher.shareSpace([], [2]))
    }

    @Test func missingSpaceMembershipAloneDoesNotPruneStashes() {
        #expect(!StashedWindowsStore.shouldPrune(hasSpaceMembership: false, windowExists: true))
        #expect(!StashedWindowsStore.shouldPrune(hasSpaceMembership: false, windowExists: nil))
        #expect(StashedWindowsStore.shouldPrune(hasSpaceMembership: false, windowExists: false))
        #expect(!StashedWindowsStore.shouldPrune(hasSpaceMembership: true, windowExists: false))
    }
}
