//
//  LoopEntryPoint.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//

import ArgumentParser
import SwiftUI

/// Picks between the app and the command line tool before SwiftUI starts, since both share this binary
@main
enum LoopEntryPoint {
    @MainActor
    static func main() {
        switch LaunchMode.current() {
        case .cli:
            LoopCLICommand.runFromCommandLine()
        case .gui:
            LoopApp.main()
        }
    }
}
