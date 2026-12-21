//
//  IconImageTests.swift
//  LoopTests
//
//  Created by Kai Azim on 2026-12-20.
//

@testable import Loop
import Testing

struct IconImageTests {
    @Test(arguments: Icon.all)
    func everyIconHasARenderedImage(icon: Icon) {
        #expect(IconManager.image(forAssetNamed: icon.assetName) != nil)
    }
}
