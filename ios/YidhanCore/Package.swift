// swift-tools-version: 6.0
import PackageDescription

// The app's core: crypto, models, the note HTML schema and the sync engine, as later
// milestones add them. It builds for macOS as well as iOS so `swift test` runs on a Mac
// with no simulator.
//
// Two libraries. `YidhanCore` has no network code: the session state machine talks to
// an `AuthGateway` protocol. `YidhanSupabase` is the only target that links
// supabase-swift, and every client it builds takes an injected URLSession, so its tests
// answer every request from a recorder and nothing reaches the network.
let package = Package(
    name: "YidhanCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "YidhanCore", targets: ["YidhanCore"]),
        .library(name: "YidhanSupabase", targets: ["YidhanSupabase"]),
    ],
    dependencies: [
        // libsodium, for Argon2id only (`crypto_pwhash`). swift-sodium is the libsodium
        // author's own package (ISC). Its last tag, 0.9.1, is from 2020 and carries
        // libsodium 1.0.18, so this pins a commit on `master` instead. Only the C library
        // product is linked; the Swift wrapper is not built.
        .package(
            url: "https://github.com/jedisct1/swift-sodium.git",
            revision: "19d6edbb70bce36891993518cd399a043153007a"
        ),
        // Parses stored note HTML into the schema model (NoteHTML/). MIT licence.
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.0"),
        // The official Supabase client: auth now, PostgREST and Realtime from 166-2 on.
        // MIT licence. Linked only by YidhanSupabase.
        .package(url: "https://github.com/supabase/supabase-swift.git", exact: "2.55.8"),
    ],
    targets: [
        .target(
            name: "YidhanCore",
            dependencies: [
                .product(name: "Clibsodium", package: "swift-sodium"),
                "SwiftSoup",
            ]
        ),
        .testTarget(name: "YidhanCoreTests", dependencies: ["YidhanCore"], exclude: ["NoteHTML/Fixtures"]),
        .target(
            name: "YidhanSupabase",
            dependencies: [
                "YidhanCore",
                .product(name: "Supabase", package: "supabase-swift"),
            ]
        ),
        .testTarget(name: "YidhanSupabaseTests", dependencies: ["YidhanSupabase", "YidhanCore"]),
    ]
)
