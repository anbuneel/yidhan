// swift-tools-version: 6.0
import PackageDescription

// Throwaway model for the TextKit 2 spike (plan item 167, session 167-1). Not the real
// schema model or serializer: 167-2 builds those in YidhanCore. Builds for macOS so the
// round-trip proof runs under `swift test` with no simulator.
let package = Package(
    name: "SpikeModel",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "SpikeModel", targets: ["SpikeModel"]),
    ],
    targets: [
        .target(name: "SpikeModel"),
        .testTarget(name: "SpikeModelTests", dependencies: ["SpikeModel"]),
    ]
)
