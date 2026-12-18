// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "GhostState",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GhostCore", targets: ["GhostCore"]),
        .executable(name: "ghoststate", targets: ["ghoststate"]),
        .executable(name: "ghoststated", targets: ["ghoststated"]),
        .executable(name: "ghoststate-apple", targets: ["ghoststate-apple"]),
    ],
    targets: [
        .target(name: "GhostCore"),
        .executableTarget(name: "ghoststate", dependencies: ["GhostCore"]),
        .executableTarget(name: "ghoststated", dependencies: ["GhostCore"]),
        // Apple's on-device model behind the OpenAI chat API (macOS 26+; a stub on older SDKs).
        .executableTarget(name: "ghoststate-apple", dependencies: ["GhostCore"]),
        // The Mac app (window, menu bar, settings). scripts/build-app.sh wraps it in a .app bundle.
        .executableTarget(name: "GhostStateApp", dependencies: ["GhostCore"]),
        // Self-contained checks runner: works with the Command Line Tools alone.
        // Moves to Swift Testing once Xcode is available locally and in CI.
        .executableTarget(name: "GhostCoreChecks", dependencies: ["GhostCore"], path: "Tests/GhostCoreChecks"),
        // A fake inference engine the checks launch instead of real 20 GB models.
        .executableTarget(name: "FakeEngine", dependencies: ["GhostCore"], path: "Tests/FakeEngine"),
    ]
)
