// swift-tools-version: 6.0
@preconcurrency import PackageDescription

#if TUIST
import ProjectDescription

let packageSettings = PackageSettings(targetSettings: [
    // Tuist 4.148.3 emits "main-actor", which Xcode does not recognize.
    "KeyboardShortcuts": .settings(base: ["SWIFT_DEFAULT_ACTOR_ISOLATION": "MainActor"]),
])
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
