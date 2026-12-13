// swift-tools-version: 6.0
import PackageDescription

// The app's core: crypto, models, the note HTML schema and the sync engine, as later
// milestones add them. It builds for macOS as well as iOS so `swift test` runs on a Mac
// with no simulator.
let package = Package(
    name: "YidhanCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "YidhanCore", targets: ["YidhanCore"]),
    ],
    dependencies: [
        // Parses stored note HTML into the schema model (NoteHTML/). MIT licence.
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.0"),
    ],
    targets: [
        .target(name: "YidhanCore", dependencies: ["SwiftSoup"]),
        .testTarget(name: "YidhanCoreTests", dependencies: ["YidhanCore"], exclude: ["NoteHTML/Fixtures"]),
    ]
)
