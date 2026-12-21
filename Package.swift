// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Brightside",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure, AppKit-free logic: which display has focus, how dim each one should be,
        // and the persisted preferences. Everything here is unit tested.
        .target(name: "BrightsideCore"),
        // The menu bar app itself: overlays, cursor tracking and the status menu.
        .executableTarget(name: "Brightside", dependencies: ["BrightsideCore"]),
        .testTarget(name: "BrightsideCoreTests", dependencies: ["BrightsideCore"]),
    ]
)
