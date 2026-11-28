// swift-tools-version: 6.0
import Foundation
import PackageDescription

// With only the Command Line Tools installed (no Xcode), SwiftPM does not find
// the swift-testing macro plugin on its own. Point the compiler at it when present.
let cltTestingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugins)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugins])]
    : []

// Pure logic: physics, behavior state machine, pixel-art sprites. Shared by both platforms.
let core: [Target] = [
    .target(name: "SheepCore"),
    .testTarget(name: "SheepCoreTests", dependencies: ["SheepCore"], swiftSettings: testSettings),
]

#if os(Windows)
// Win32 shell: layered windows, notification-area icon, mouse dragging, rendering.
// Same product name as on macOS, so `swift run DesktopSheep` works on both.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let manifest = packageRoot + "/Sources/DesktopSheepWin/DesktopSheep.exe.manifest"
let platformTargets: [Target] = [
    .executableTarget(
        name: "DesktopSheep",
        dependencies: ["SheepCore"],
        path: "Sources/DesktopSheepWin",
        exclude: ["DesktopSheep.exe.manifest"],
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: [
            .linkedLibrary("User32"), .linkedLibrary("Gdi32"), .linkedLibrary("Shell32"),
            .linkedLibrary("Comctl32"), .linkedLibrary("Dwmapi"), .linkedLibrary("Winmm"),
            .linkedLibrary("Advapi32"),
            // A GUI app (no console window), with the manifest for themed controls and DPI awareness.
            .unsafeFlags([
                "-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup",
                "-Xlinker", "/MANIFEST:EMBED", "-Xlinker", "/MANIFESTINPUT:\(manifest)",
            ]),
        ]
    ),
]
#else
let platformTargets: [Target] = [
    // AppKit shell: windows, menu bar item, mouse dragging, rendering.
    .executableTarget(name: "DesktopSheep", dependencies: ["SheepCore"]),
    // Art experiments: renders preview sheets of candidate art styles (docs/previews).
    .executableTarget(name: "ArtLab", dependencies: ["SheepCore"]),
]
#endif

let package = Package(
    name: "DesktopSheep",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "DesktopSheep", targets: ["DesktopSheep"]),
    ],
    targets: core + platformTargets
)
