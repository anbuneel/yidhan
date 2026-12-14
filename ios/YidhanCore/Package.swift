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
//
// The `YidhanCore` library also carries the `YidhanStore` target, the only one that
// links GRDB. The crypto, note HTML and editor code in the `YidhanCore` target never
// imports it: the save pipeline hands the store a `NoteWrite` through the
// `NoteWriteStore` protocol.
let package = Package(
    name: "YidhanCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "YidhanCore", targets: ["YidhanCore", "YidhanStore"]),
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
        // SQLite for the local notes table and sync queue (milestone 167-6 on). MIT
        // licence. The latest release when it was added. Linked only by YidhanStore.
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
    ],
    targets: [
        .target(
            name: "YidhanCore",
            dependencies: [
                .product(name: "Clibsodium", package: "swift-sodium"),
                "SwiftSoup",
            ],
            // The suggested passphrase's word list, a copy of src/data/passphraseWords.ts.
            resources: [.copy("Resources/passphrase-words.txt")]
        ),
        .testTarget(name: "YidhanCoreTests", dependencies: ["YidhanCore"], exclude: ["NoteHTML/Fixtures"]),
        .target(
            name: "YidhanSupabase",
            dependencies: [
                "YidhanCore",
                // 168-5: `SessionFactory` builds the sync engine's owner (`NoteSyncHost`)
                // next to the session.
                "YidhanStore",
                .product(name: "Supabase", package: "supabase-swift"),
            ]
        ),
        .testTarget(name: "YidhanSupabaseTests", dependencies: ["YidhanSupabase", "YidhanCore"]),
        .target(
            name: "YidhanStore",
            dependencies: [
                "YidhanCore",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        // The store tests also run the sync writes end to end: the store, the
        // transport and `SupabaseNoteWriteServer` over a fake PostgREST (168-2).
        .testTarget(
            name: "YidhanStoreTests",
            dependencies: [
                "YidhanStore",
                "YidhanCore",
                "YidhanSupabase",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Supabase", package: "supabase-swift"),
            ]
        ),
    ]
)
