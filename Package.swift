// swift-tools-version: 6.0
@preconcurrency import PackageDescription

#if TUIST
import ProjectDescription

let packageSettings = PackageSettings(
    baseSettings: .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"]),
    targetSettings: [
        // Align all SwiftPM dependency deployment targets with MoePeek (macOS 15.0).
        // Mixing deployment targets across the macOS 13 boundary causes Swift 6.3 / Xcode 26.6
        // Release builds to link an undersized (112-byte) `Clock.sleep(for:)` async context
        // record from < macOS 13 targets (e.g. KeyboardShortcuts) with a 128-byte body from
        // macOS 15+ targets, corrupting the task allocator and aborting in `swift_task_dealloc`
        // (swiftlang/swift#86204).
        "ConcurrencyExtras": .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"]),
        "Defaults": .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"]),
        // Tuist 4.148.3 emits "main-actor", which Xcode does not recognize.
        "KeyboardShortcuts": .settings(base: [
            "MACOSX_DEPLOYMENT_TARGET": "15.0",
            "SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor",
        ]),
        "SwiftUIMath": .settings(base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"]),
    ]
)
#endif

let package = Package(
    name: "MoePeek",
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", exact: "3.1.0"),
        .package(url: "https://github.com/sindresorhus/Defaults", from: "9.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.0.0"),
        .package(url: "https://github.com/gonzalezreal/textual", from: "0.5.0"),
    ]
)
