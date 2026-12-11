// swift-tools-version: 6.0
import Foundation
import PackageDescription

// In the monorepo, link the sibling `packages/feedback-swift` package for the native
// Send Feedback sheet. In standalone open-source checkouts, build with zero external
// dependencies and route Send Feedback to GitHub Issues.
let monorepoFeedbackPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../../packages/feedback-swift/Package.swift")
    .standardizedFileURL.path
let hasMonorepoFeedback = FileManager.default.fileExists(atPath: monorepoFeedbackPath)

var packageDependencies: [Package.Dependency] = []
var macTargetDependencies: [Target.Dependency] = ["HoloDiscCore"]
var macSwiftSettings: [SwiftSetting] = []
var testTargetDependencies: [Target.Dependency] = ["HoloDiscCore", "CHoloDiscFast"]

if hasMonorepoFeedback {
    packageDependencies.append(.package(path: "../../../packages/feedback-swift"))
    macTargetDependencies.append(.product(name: "CosmoFeedbackCore", package: "feedback-swift"))
    macTargetDependencies.append(.product(name: "CosmoFeedbackUI", package: "feedback-swift"))
    macSwiftSettings.append(.define("HOLODISC_MONOREPO_FEEDBACK"))
    testTargetDependencies.append(.product(name: "CosmoFeedbackCore", package: "feedback-swift"))
}

let package = Package(
    name: "HoloDisc",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "HoloDiscMac", targets: ["HoloDiscMac"]),
        .executable(name: "HoloDiscLiveActivity", targets: ["HoloDiscLiveActivity"]),
        .executable(name: "holodisc-mcp", targets: ["HoloDiscMCP"]),
        .library(name: "HoloDiscCore", targets: ["HoloDiscCore"]),
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "CSCSIBurner",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "CHoloDiscFast",
            cSettings: [
                .unsafeFlags(["-O3"]),
            ]
        ),
        .target(
            name: "HoloDiscCore",
            dependencies: ["CSCSIBurner", "CHoloDiscFast"],
            linkerSettings: [
                .linkedFramework("CoreText"),
                .linkedFramework("ModelIO"),
                .linkedFramework("Metal"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Security"),
                .linkedFramework("CoreML"),
            ]
        ),
        .executableTarget(
            name: "HoloDiscMac",
            dependencies: macTargetDependencies,
            resources: [
                .copy("Resources/AppIcons"),
            ],
            swiftSettings: macSwiftSettings,
            linkerSettings: [
                .linkedFramework("MetalKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("AuthenticationServices"),
                .linkedFramework("Network"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .executableTarget(
            name: "HoloDiscLiveActivity",
            dependencies: ["HoloDiscCore"],
            swiftSettings: [
                .unsafeFlags(["-application-extension"]),
            ],
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("WidgetKit"),
                .unsafeFlags(["-Xlinker", "-application_extension"]),
            ]
        ),
        .executableTarget(
            name: "HoloDiscMCP",
            dependencies: ["HoloDiscCore"]
        ),
        .testTarget(
            name: "HoloDiscTests",
            dependencies: testTargetDependencies
        ),
    ],
    swiftLanguageModes: [.v6]
)
