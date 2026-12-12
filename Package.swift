// swift-tools-version: 5.9

import PackageDescription

// ChatKit is the chat interface shared by Latch Mobile and Overlord Mobile.
//
// ChatCore holds Foundation-only values and rules: what a conversation looks
// like once it is ready to draw, and the pure decisions about how it behaves.
// It builds and tests on macOS without a simulator.
//
// ChatUI draws those values with SwiftUI. It depends on ChatCore and Apple
// frameworks only. Neither target may depend on Latch, Overlord, DictationKit
// or any transport: the host app maps its own data into ChatCore values and
// handles every intent the views emit.
let package = Package(
    name: "ChatKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatCore", targets: ["ChatCore"]),
        .library(name: "ChatUI", targets: ["ChatUI"]),
    ],
    targets: [
        .target(name: "ChatCore"),
        .target(name: "ChatUI", dependencies: ["ChatCore"]),
        .testTarget(
            name: "ChatCoreTests",
            dependencies: ["ChatCore"],
            resources: [.copy("assistant-messages.json")]
        ),
        .testTarget(name: "ChatUITests", dependencies: ["ChatUI"]),
    ]
)
