import ArgumentParser
import SwiftUI

@main
struct LoopEntryPoint {
    @MainActor
    static func main() {
        switch LaunchMode.current() {
        case .cli:
            LoopCLICommand.main()
        case .gui:
            LoopApp.main()
        }
    }
}
