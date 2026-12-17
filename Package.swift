// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Flick",
    platforms: [.macOS("26.0")],
    dependencies: [
        // Updates: checks the feed attached to the latest GitHub release.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0"),
    ],
    targets: [
        // Pure logic: ordering, layout, navigation and key handling. No AppKit, fully unit tested.
        .target(name: "SwitcherCore"),
        .executableTarget(
            name: "Flick",
            dependencies: ["SwitcherCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(name: "SwitcherCoreTests", dependencies: ["SwitcherCore"]),
    ],
    swiftLanguageModes: [.v6]
)
