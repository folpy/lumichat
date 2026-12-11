// swift-tools-version: 5.9
import PackageDescription

// Projekt je záměrně bez těžkých závislostí třetích stran.
// LumichatCore obsahuje veškerou logiku (síť, SSE, MCP, úložiště) a je testovatelné bez GUI.
// Lumichat je tenká SwiftUI vrstva nad jádrem.
let package = Package(
    name: "Lumichat",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Lumichat", targets: ["Lumichat"]),
        .library(name: "LumichatCore", targets: ["LumichatCore"]),
    ],
    targets: [
        .target(name: "LumichatCore", path: "Sources/LumichatCore"),
        .executableTarget(name: "Lumichat", dependencies: ["LumichatCore"], path: "Sources/Lumichat"),
        .testTarget(
            name: "LumichatTests",
            dependencies: ["LumichatCore"],
            path: "Tests/LumichatTests",
            sources: ["TestCases.swift", "XCTestBridge.swift"]
        ),
    ]
)
