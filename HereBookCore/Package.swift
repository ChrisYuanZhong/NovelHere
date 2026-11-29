// swift-tools-version: 6.0
import PackageDescription

// One target per module under Sources/<Target>, tests under Tests/<Target>Tests.
// Every test target bundles its Fixtures directory:
// Bundle.module.url(forResource: "Fixtures", withExtension: nil).

/// A module and the other modules of this package it imports. The list is complete (no
/// reliance on transitive imports), and the module's test target gets the same list.
struct Module {
    var name: String
    var uses: [String] = []
    var external: [Target.Dependency] = []
    var linkerSettings: [LinkerSetting] = []

    var target: Target {
        .target(
            name: name,
            dependencies: uses.map { .target(name: $0) } + external,
            linkerSettings: linkerSettings
        )
    }

    var testTarget: Target {
        .testTarget(
            name: "\(name)Tests",
            dependencies: ([name] + uses).map { .target(name: $0) },
            resources: [.copy("Fixtures")]
        )
    }
}

/// Pure logic (M0, M1): no I/O beyond reading a book file, no dependency on each other
/// except through CoreModel.
let logicModules = [
    Module(name: "CoreModel"),
    Module(name: "TXTImport", uses: ["CoreModel"]),
    Module(
        name: "EPUBImport",
        uses: ["CoreModel"],
        external: [.product(name: "ZIPFoundation", package: "ZIPFoundation")],
        // System libxml2 (`import libxml2`); the SDK ships its module map.
        linkerSettings: [.linkedLibrary("xml2")]
    ),
    Module(name: "TTSConfig", uses: ["CoreModel"]),
    Module(name: "TTSControl", uses: ["CoreModel"]),
    Module(name: "TTSPlanning", uses: ["CoreModel"]),
]

/// The listening build (M2). `ListeningContracts` holds the protocols and values that cross
/// module boundaries; the modules below it depend on the contracts and on logic modules,
/// never on each other, so each compiles and is tested alone. The app target (and later
/// `Listening`) wires the concrete types together.
let listeningModules = [
    Module(name: "ListeningContracts", uses: ["CoreModel", "TTSConfig", "TTSControl", "TTSPlanning"]),
    // SQLite: schema, repositories, usage and link memory, the audio-piece index, settings,
    // the diagnostics log.
    Module(
        name: "Storage",
        uses: ["ListeningContracts", "CoreModel", "TTSConfig", "TTSControl", "TTSPlanning"],
        external: [.product(name: "GRDB", package: "GRDB.swift")]
    ),
    // The URLSession client: streaming synthesis, the keyless check, the path monitor.
    Module(name: "AzureTTS", uses: ["ListeningContracts", "CoreModel", "TTSConfig", "TTSControl"]),
    // MP3 -> canonical PCM, silence analysis, sentence alignment, MP3 truncation.
    Module(name: "AudioCodec", uses: ["ListeningContracts", "CoreModel", "TTSPlanning"]),
    // Piece files on disk, kept in step with the index.
    Module(name: "AudioStore", uses: ["ListeningContracts", "CoreModel", "TTSPlanning"]),
    // The audio graph and the on-device voices.
    Module(name: "Playback", uses: ["ListeningContracts", "CoreModel"]),
    // Importing a file into the library and serving chapter text.
    Module(name: "BookLibrary", uses: ["ListeningContracts", "CoreModel", "TXTImport", "EPUBImport"]),
    // SynthesisScheduler and PlaybackCoordinator.
    Module(name: "Listening", uses: ["ListeningContracts", "CoreModel", "TTSConfig", "TTSControl", "TTSPlanning"]),
]

let modules = logicModules + listeningModules

let package = Package(
    name: "HereBookCore",
    platforms: [
        .iOS("27.0"),
        // Same OS generation as the iOS target, so `swift test` on the Mac sees the same APIs.
        .macOS("27.0"),
    ],
    products: modules.map { .library(name: $0.name, targets: [$0.name]) } + [
        // What the app links: every module.
        .library(name: "HereBookCore", targets: modules.map(\.name)),
    ],
    dependencies: [
        // MIT. Used by EPUBImport only.
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
        // MIT. Used by Storage only.
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
    ],
    targets: modules.map(\.target) + modules.map(\.testTarget) + [
        // Cross-module contracts of the logic modules: what one hands to the next, and the
        // scripted-network simulations of PLAN 6.7.
        .testTarget(name: "IntegrationTests", dependencies: logicModules.map { .target(name: $0.name) }),
    ]
)
