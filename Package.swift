// swift-tools-version: 5.10
import PackageDescription
import Foundation

// The Mac app by default. "Server mode" (always on Linux and Windows, on macOS with QAI_SERVER=1) builds
// `qai-server`, the same stores behind a JSON-lines protocol for the desktop app, instead of the SwiftUI app.
#if os(macOS)
let server = ProcessInfo.processInfo.environment["QAI_SERVER"] == "1"
#else
let server = true
#endif

let app: Target = server
    ? .executableTarget(name: "qai-server", dependencies: ["QuantizeCore"], path: "Sources",
                        sources: ["QuantizeAI/Stores.swift", "QuantizeAI/StudioStores.swift", "QuantizeAI/Studio.swift",
                                  "QuantizeAI/NvidiaView.swift", "QuantizeAI/ToolServers.swift", "Server"],
                        swiftSettings: [.define("QAI_SERVER")])
    : .executableTarget(name: "QuantizeAI", dependencies: ["QuantizeCore"], path: "Sources/QuantizeAI")

let package = Package(
    name: "QuantizeAI",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "QuantizeCore", path: "Sources/QuantizeCore"),
        app,
        .executableTarget(name: "qai", dependencies: ["QuantizeCore"], path: "Sources/qai"),
    ]
)
