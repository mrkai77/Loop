#!/usr/bin/env swift
//
//  RenderAppIcon.swift
//  Loop
//
//  Created by Kai Azim on 2026-12-20.
//
//  Usage: swift Scripts/RenderAppIcon.swift <path/to/AppIcon.icon> <output.png> [size]
//
//  Renders an Icon Composer `.icon` file to a PNG exactly as macOS draws it in Finder and the Dock, with top-down
//  lighting. The asset compiler's own flat rendering of a `.icon` bakes in diagonal lighting instead.
//
//  It compiles the icon into a throwaway app bundle, the same as building Loop with that icon as the default, and asks
//  macOS for that app's icon. macOS draws it in your current icon style, so set Appearance > Icon & widget style to
//  Default first. `size` is in pixels and defaults to 1024.
//
//  Each icon's "AppIcon-<name>-Rendered" image set holds a 512 px (1x) and a 1024 px (2x) render.
//

import AppKit
import ImageIO
import UniformTypeIdentifiers

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard (3...4).contains(arguments.count) else {
    fail("usage: RenderAppIcon.swift <AppIcon.icon> <output.png> [size]")
}

let iconURL = URL(fileURLWithPath: arguments[1])
let outputURL = URL(fileURLWithPath: arguments[2])
guard let size = arguments.count == 4 ? Int(arguments[3]) : 1024, size > 0 else {
    fail("size must be a positive number of pixels")
}

let iconName = iconURL.deletingPathExtension().lastPathComponent
guard FileManager.default.fileExists(atPath: iconURL.appendingPathComponent("icon.json").path) else {
    fail("\(iconURL.path) isn't an Icon Composer document")
}

if let style = UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme"),
   ["Dark", "Clear", "Tinted"].contains(where: style.contains) {
    print("warning: Your icon style is \(style), so the icon is drawn in that style rather than the default one")
}

// MARK: - Throwaway app

func run(_ path: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        fail("couldn't run \(path): \(error.localizedDescription)")
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        fail("\(([path] + arguments).joined(separator: " ")) failed")
    }
}

// A new path and bundle identifier each time, so macOS can't answer from its icon cache
let identifier = UUID().uuidString
let appURL = FileManager.default.temporaryDirectory.appendingPathComponent("RenderAppIcon-\(identifier).app")
let resourcesURL = appURL.appendingPathComponent("Contents/Resources")
let executableURL = appURL.appendingPathComponent("Contents/MacOS/RenderAppIcon")
defer { try? FileManager.default.removeItem(at: appURL) }

do {
    try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: executableURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Without an executable, macOS badges the icon as an app that can't open
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executableURL)

    let infoPlist: [String: Any] = [
        "CFBundleIdentifier": "com.MrKai77.Loop.RenderAppIcon.\(identifier)",
        "CFBundlePackageType": "APPL",
        "CFBundleExecutable": executableURL.lastPathComponent,
        "CFBundleIconName": iconName,
        "CFBundleIconFile": iconName
    ]
    try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        .write(to: appURL.appendingPathComponent("Contents/Info.plist"))
} catch {
    fail("couldn't create the app bundle: \(error.localizedDescription)")
}

run("/usr/bin/xcrun", [
    "actool", iconURL.path,
    "--compile", resourcesURL.path,
    "--platform", "macosx",
    "--minimum-deployment-target", "13.0",
    "--app-icon", iconName,
    "--output-partial-info-plist", appURL.appendingPathComponent("partial.plist").path
])

// MARK: - Render

let icon = NSWorkspace.shared.icon(forFile: appURL.path)

// sRGB, since Display P3 makes the asset compiler store an extra lossless copy of each image
guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
          data: nil,
          width: size,
          height: size,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
else {
    fail("couldn't create the canvas")
}

NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
NSGraphicsContext.current?.imageInterpolation = .high
icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.current = nil

guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil)
else {
    fail("couldn't write \(outputURL.path)")
}

CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
    fail("couldn't write \(outputURL.path)")
}

print("Rendered \(iconURL.lastPathComponent) to \(outputURL.path) (\(size) px)")
