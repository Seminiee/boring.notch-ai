// swift-tools-version:5.9
// Standalone test harness for the AI Control Center core.
// `Sources/AIControlCenterCore` is a symlink to `boringNotch/AIControlCenter/Core`, so the
// exact files compiled into the app are tested here without an Xcode test target.
import PackageDescription

let package = Package(
    name: "AIControlCenterTests",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AIControlCenterCore", path: "Sources/AIControlCenterCore"),
        // BoringNotchXPCHelper/CodexBarProcessRunner.swift (symlinked): the helper's CLI runner.
        .target(name: "HelperRunner", path: "Sources/HelperRunner"),
        .testTarget(
            name: "AIControlCenterCoreTests",
            dependencies: ["AIControlCenterCore", "HelperRunner"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
