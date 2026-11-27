// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "QuantizeAI",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "QuantizeCore", path: "Sources/QuantizeCore"),
        .executableTarget(name: "QuantizeAI", dependencies: ["QuantizeCore"], path: "Sources/QuantizeAI"),
        .executableTarget(name: "qai", dependencies: ["QuantizeCore"], path: "Sources/qai"),
    ]
)
