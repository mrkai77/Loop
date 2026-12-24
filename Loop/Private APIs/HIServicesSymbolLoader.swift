//
//  HIServicesSymbolLoader.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-21.
//

import CoreGraphics
import Darwin
import Scribe

/// Loads private functions from HIServices, including the Dock's
@Loggable(style: .static)
enum HIServicesSymbolLoader {
    private static let frameworkPath = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"

    private static let handle: UnsafeMutableRawPointer? = {
        guard let handle = dlopen(frameworkPath, RTLD_LAZY) else {
            log.error("failed to open \(frameworkPath)")
            return nil
        }
        return handle
    }()

    private static func loadSymbol<T>(_ name: StaticString) -> T? {
        guard let handle else {
            log.error("no handle; cannot load symbol \(name)")
            return nil
        }

        // Clear any prior error
        dlerror()

        guard let sym = dlsym(handle, name.description) else {
            if let err = dlerror() {
                log.error("failed to load symbol \(name): \(String(cString: err))")
            } else {
                log.error("failed to load symbol \(name)")
            }
            return nil
        }

        return unsafeBitCast(sym, to: T.self)
    }
}

extension HIServicesSymbolLoader {
    /// Message values are described by `CoreDockDragWindowMessage`
    typealias CoreDockSendDragWindowMessageFunc = @convention(c) (_ message: Int32, _ wid: CGWindowID) -> ()
    static let CoreDockSendDragWindowMessage: CoreDockSendDragWindowMessageFunc? = loadSymbol("CoreDockSendDragWindowMessage")
}

enum CoreDockDragWindowMessage: Int32 {
    case begin = 1
    case end = 2
}
