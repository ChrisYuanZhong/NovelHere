// swift-tools-version: 6.0
import PackageDescription

// One target per module, under Sources/<Target> unless `path` says otherwise; tests under
// Tests/<Target>Tests. Every test target bundles its Fixtures directory:
// Bundle.module.url(forResource: "Fixtures", withExtension: nil).

/// A module and the other modules of this package it imports. The list is complete (no
/// reliance on transitive imports), and the module's test target gets the same list plus
/// `testUses` and `testExternal`.
struct Module {
    var name: String
    var uses: [String] = []
    var external: [Target.Dependency] = []
    var linkerSettings: [LinkerSetting] = []
    /// The sources directory, relative to the package; nil is Sources/<name>.
    var path: String? = nil
    /// Modules only the tests import: real implementations a test runs against (an
    /// in-memory database, for example) where the module itself takes a protocol.
    var testUses: [String] = []
    /// Third-party products only the tests import (to build fixtures).
    var testExternal: [Target.Dependency] = []

    var target: Target {
        .target(
            name: name,
            dependencies: uses.map { .target(name: $0) } + external,
            path: path,
            linkerSettings: linkerSettings
        )
    }

    var testTarget: Target {
        .testTarget(
            name: "\(name)Tests",
            dependencies: ([name] + uses + testUses).map { .target(name: $0) } + testExternal,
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
    // MOBI 6 and KF8 (AZW3) books: PalmDB records, PalmDOC and HUFF/CDIC text, KF8's
    // skeleton and fragments, fed to the EPUB converter (decision 72). Written from public
    // format descriptions only (PLAN 14).
    Module(name: "MOBIImport", uses: ["CoreModel", "EPUBImport"]),
    // PDF text, reflowed into paragraphs and chapters (PDFKit; decision 71); without an
    // outline, chapters come from TXTImport's chapter rules.
    Module(name: "PDFImport", uses: ["CoreModel", "TXTImport"]),
    // FictionBook 2, plain or zipped, on EPUBImport's XML parser and ZIP reader (decision 72);
    // TXTImport for what section titles say (a part's chapters, a chapter's scenes). The tests
    // build their zipped fixtures as ZIP archives.
    Module(
        name: "FB2Import", uses: ["CoreModel", "EPUBImport", "TXTImport"],
        testExternal: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]
    ),
    // Word documents (Office Open XML), on EPUBImport's XML parser and ZIP reader (decision 72);
    // TXTImport's chapter-heading rules for documents without heading styles. The tests build
    // their documents as ZIP archives.
    Module(
        name: "DOCXImport", uses: ["CoreModel", "EPUBImport", "TXTImport"],
        testExternal: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]
    ),
    // RTF (the system's reader), single HTML files (the EPUB converter) and Markdown
    // (Foundation's parser) (decision 72). TXTImport for its chapter-heading rules, which
    // find chapters in documents that mark none.
    Module(name: "RichTextImport", uses: ["CoreModel", "EPUBImport", "TXTImport"]),
    Module(name: "TTSConfig", uses: ["CoreModel"]),
    Module(name: "TTSControl", uses: ["CoreModel"]),
    Module(name: "TTSPlanning", uses: ["CoreModel"]),
]

/// The listening build (M2). `ListeningContracts` holds the protocols and values that cross
/// module boundaries; the modules below it depend on the contracts and on logic modules,
/// never on each other, so each compiles and is tested alone.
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
]

/// The paged reader's parts that need no UIKit (M4), tested on the Mac: imported fonts
/// (CoreText), and the pagination the reader lays pages out with.
let readerModules = [
    // Font files under Application Support/Fonts, registered for the process.
    Module(name: "ReaderFonts"),
    // CoreText pagination and page ranges (PLAN 4.5 paged reader), and the scrolling
    // reader's chapter columns and their slices. It names UIKit's (on the Mac AppKit's)
    // paragraph style only, so the string's paragraph styles can be set and read by name.
    // The timing tests read the owner's test EPUB (skipped when absent);
    // the language test imports a TXT book, which declares no language.
    Module(name: "ReaderLayout", uses: ["CoreModel"], testUses: ["EPUBImport", "TXTImport"]),
]

/// The listening layer and the library (M3). Three modules are written side by side and
/// meet only in `ListeningShared`, which none of their authors edits: the scheduler and the
/// coordinator talk through `SynthesisScheduling`, and both read books through
/// `BookTextSource`, which `BookLibrary` implements. `Listening` builds the concrete parts
/// and hands the app one object (`NovelHereServices`).
///
///     ListeningShared  <- BookLibrary
///                      <- ListeningScheduler   (+ AudioCodec, AudioStore, TTSConfig)
///                      <- ListeningCoordinator (+ AudioCodec)
///     Listening        <- all of the above, Storage, AzureTTS
let layerModules = [
    // The scheduler <-> coordinator interface, the book-text interface, the injected clock
    // with timers, a stream broadcaster.
    Module(
        name: "ListeningShared",
        uses: ["ListeningContracts", "CoreModel", "TTSControl", "TTSPlanning"],
        path: "Sources/Listening/Shared",
        testUses: ["ListeningTestSupport"]
    ),
    // Importing a file into the library and serving chapter text.
    Module(
        name: "BookLibrary",
        uses: [
            "ListeningShared", "ListeningContracts", "CoreModel", "TXTImport", "EPUBImport", "MOBIImport", "PDFImport",
            "FB2Import", "DOCXImport", "RichTextImport", "TTSPlanning",
        ],
        testUses: ["Storage"],
        // The tests build their EPUB fixtures as ZIP archives.
        testExternal: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]
    ),
    // `SynthesisScheduler`: gate, limiter, ledger, planners, provider calls, piece sinks.
    Module(
        name: "ListeningScheduler",
        uses: [
            "ListeningShared", "ListeningContracts", "CoreModel", "TTSConfig", "TTSControl", "TTSPlanning",
            "AudioCodec", "AudioStore",
        ],
        path: "Sources/Listening/Scheduler",
        testUses: ["Storage", "ListeningTestSupport"]
    ),
    // `PlaybackCoordinator`: commands, render items, highlight, hand-off, lifecycle.
    Module(
        name: "ListeningCoordinator",
        uses: ["ListeningShared", "ListeningContracts", "CoreModel", "TTSControl", "TTSPlanning", "AudioCodec"],
        path: "Sources/Listening/Coordinator",
        testUses: ["ListeningTestSupport"]
    ),
    // `NovelHereServices`: builds everything at launch and is what the app talks to.
    Module(
        name: "Listening",
        uses: [
            "ListeningShared", "BookLibrary", "ListeningScheduler", "ListeningCoordinator",
            "ListeningContracts", "CoreModel", "TTSConfig", "TTSControl", "TTSPlanning",
            "Storage", "AzureTTS", "AudioCodec", "AudioStore", "ReaderFonts",
        ],
        path: "Sources/Listening/Facade",
        testUses: ["Playback", "ListeningTestSupport"]
    ),
]

/// The app's side of the listening layer, still UI-free: the system adapters the coordinator
/// asks for (audio session, Now Playing, remote commands, background tasks), the Keychain
/// secret store, the system's events as `SystemEvent` values, and the environment the app
/// launches `NovelHereServices` with. iOS-only parts are behind `#if os(iOS)`; the rest is
/// tested on the Mac.
let appModules = [
    Module(
        name: "SystemAdapters",
        uses: [
            "Listening", "ListeningCoordinator", "ListeningContracts", "CoreModel", "TTSConfig", "AzureTTS",
            "Playback",
        ]
    ),
]

let modules = logicModules + listeningModules + readerModules + layerModules + appModules

let package = Package(
    name: "NovelHereCore",
    platforms: [
        .iOS("18.4"),
        // Same OS generation as the iOS target, so `swift test` on the Mac sees the same APIs.
        .macOS("15.4"),
    ],
    products: modules.map { .library(name: $0.name, targets: [$0.name]) } + [
        // What the app links: every module.
        .library(name: "NovelHereCore", targets: modules.map(\.name)),
    ],
    dependencies: [
        // MIT. Used by EPUBImport only.
        .package(url: "https://github.com/weichsel/ZIPFoundation", from: "0.9.19"),
        // MIT. Used by Storage only.
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.0"),
    ],
    targets: modules.map(\.target) + modules.map(\.testTarget) + [
        // The listening layer's test doubles (a clock that moves when a test moves it, book
        // text held in memory): built for the tests only, never into the app.
        .target(
            name: "ListeningTestSupport",
            dependencies: ["ListeningShared", "ListeningContracts", "CoreModel", "TTSPlanning"],
            path: "Tests/ListeningTestSupport"
        ),
        // Cross-module contracts of the logic modules: what one hands to the next, and the
        // scripted-network simulations of PLAN 6.7.
        .testTarget(name: "IntegrationTests", dependencies: logicModules.map { .target(name: $0.name) }),
    ]
)
