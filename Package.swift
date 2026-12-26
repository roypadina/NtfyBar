// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NtfyBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "NtfyBarCore",
            targets: ["NtfyBarCore"]
        ),
        .executable(
            name: "NtfyBarApp",
            targets: ["NtfyBarApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
        // The shared look. Exact: a new version may change how the app looks.
        .package(url: "https://github.com/roypadina/PadinaDesignSystem", exact: "0.1.6")
    ],
    targets: [
        .target(
            name: "NtfyBarCore",
            // ICU regex with a time limit (SafeRegex); ships with macOS.
            linkerSettings: [.linkedLibrary("icucore")]
        ),
        .executableTarget(
            name: "NtfyBarApp",
            dependencies: ["NtfyBarCore", .product(name: "Sparkle", package: "Sparkle"), "PadinaDesignSystem"],
            // SwiftUI/AppKit glue: Swift 5 mode avoids strict-concurrency friction with AppKit delegates.
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Sparkle.framework is embedded in Contents/Frameworks (Scripts/package_app.sh).
            // SwiftPM marks a binary as built with the SDK of its oldest macOS (14), and macOS then draws the controls of that time: say which SDK it is.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                                           "-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "14.0", "-Xlinker", "27.0"])]
        ),
        .testTarget(
            name: "NtfyBarCoreTests",
            dependencies: ["NtfyBarCore"]
        ),
        // The Guide and What's New (GuideKit) tests: they need the app target's GuideContent.
        .testTarget(
            name: "NtfyBarAppTests",
            dependencies: ["NtfyBarApp"]
        )
    ]
)
