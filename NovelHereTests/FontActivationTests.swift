import CoreText
import Foundation
import ListeningContracts
import Testing
import os
@testable import NovelHere

/// Apple's downloadable fonts in the reader (design-2 §5.4): the launch's activation of the
/// reader's family (no network when the asset is on the device; a purged one downloaded
/// again on any network, decision 34), of the families downloaded before (decision 79:
/// remembered, matched again with the download refused, one at a time behind the reader's,
/// forgotten when iOS removed them) and of the rest of the catalog (the probe: on the device
/// is usable and remembered, nothing downloaded), a download on a tap with Cancel and its
/// failures, what a download that makes no progress says and does (decision 32), and the
/// list read again when the fonts change.
@MainActor
struct FontActivationTests {
    @Test func openingFontListFindsUnlistedLocalFace() {
        let fonts = FontDownloader(familyNames: { [] }, resolves: { $0 == "Kaiti SC" }, memory: Memory().store)
        fonts.refreshForFontList()
        #expect(fonts.matchedFamilies.contains("Kaiti SC"))
        #expect(fonts.isUsable("Kaiti SC"))
        #expect(!fonts.isUsable("Songti SC"))
    }

    @Test func fontListOrdersBookThenAppThenRemainingLanguages() {
        let order = FontLanguageOrder(app: "en-US", book: "zh-CN")
        #expect(order.group(script: .traditional, languages: ["en"]) == "zh-Hant")
        #expect(order.group(script: nil, languages: ["en", "ja"]) == "ja")
        #expect(order.group(script: nil, languages: []) == "und")
        let chinese = FontLanguageOrder(app: "zh-Hans", book: "fr-FR")
        #expect(chinese.group(script: nil, languages: ["en", "fr"]) == "fr")
        let french = FontLanguageOrder(app: "en-US", book: "fr-FR")
        #expect(french.rank("fr") < french.rank("en"))
        #expect(french.rank("en") < french.rank("zh-Hans"))
        #expect(french.rank("zh-Hans") == french.rank("zh-Hant"))
        let noBookLanguage = FontLanguageOrder(app: "en", book: nil)
        #expect(noBookLanguage.rank("en") < noBookLanguage.rank("ja"))
    }

    @Test func chineseSectionsStayTogetherInLanguagePriorityOrder() {
        let chineseBook = FontLanguageOrder(app: "en-US", book: "zh-CN")
        #expect(chineseBook.rank("zh-Hans") == 0)
        #expect(chineseBook.rank("zh-Hant") == 1)
        #expect(chineseBook.rank("en") == 2)
        #expect(chineseBook.rank("ja") > chineseBook.rank("en"))

        let chineseApp = FontLanguageOrder(app: "zh-Hans", book: "en")
        #expect(chineseApp.rank("en") == 0)
        #expect(chineseApp.rank("zh-Hans") == 1)
        #expect(chineseApp.rank("zh-Hant") == 2)
        #expect(chineseApp.rank("fr") > chineseApp.rank("zh-Hant"))

        let noBookLanguage = FontLanguageOrder(app: "zh-Hans", book: nil)
        #expect(noBookLanguage.rank("zh-Hans") == 0)
        #expect(noBookLanguage.rank("zh-Hant") == 1)
        #expect(noBookLanguage.rank("en") > noBookLanguage.rank("zh-Hant"))
    }

    @Test(arguments: ["zh-Hans", "zh-CN", "zh_SG"])
    func simplifiedBookTakesPriorityInTraditionalChineseApp(book: String) {
        let order = FontLanguageOrder(app: "zh-Hant", book: book)
        #expect(order.rank("zh-Hans") == 0)
        #expect(order.rank("zh-Hant") == 1)
    }

    @Test(arguments: ["zh-Hant", "zh-TW", "zh-HK", "zh-MO", "yue-Hant"])
    func traditionalBookTakesPriorityInSimplifiedChineseApp(book: String) {
        let order = FontLanguageOrder(app: "zh-Hans", book: book)
        #expect(order.rank("zh-Hant") == 0)
        #expect(order.rank("zh-Hans") == 1)
    }

    /// What CoreText would do for a family, scripted.
    nonisolated enum Script: Sendable, Equatable {
        /// The asset is on the device: a match with no download.
        case onDevice
        /// Purged or never downloaded: a download.
        case downloads
        /// The download fails.
        case fails(FontDownloadFailure)
        /// The download begins, reaches half, and then nothing comes.
        case stalls
        /// The download begins, reaches half, and then repeats the same numbers every 10 ms.
        case repeats
        /// The download begins, reaches half, and then reports `stalled` every 10 ms (what
        /// CoreText does while an asset downloads, and while iOS holds it).
        case reportsStalls
    }

    /// The families the system lists, and what the matcher was asked; shared with the
    /// matcher's queue.
    nonisolated final class Device: Sendable {
        let families = OSAllocatedUnfairLock<[String]>(initialState: ["Helvetica", "PingFang SC"])
        let askedToDownload = OSAllocatedUnfairLock(initialState: false)
        let canceled = OSAllocatedUnfairLock(initialState: false)
        /// Until opened, a download waits at the start of its match (before the download).
        let gate = OSAllocatedUnfairLock(initialState: true)
        /// The families matched, in order.
        let matches = OSAllocatedUnfairLock<[String]>(initialState: [])
        /// What each family's script is, when not the matcher's.
        let scripts = OSAllocatedUnfairLock<[String: Script]>(initialState: [:])
    }

    /// A match makes the family and every family its download brings listed (the probe:
    /// matching Kaiti SC lists Kaiti TC and STKaiti too).
    nonisolated struct ScriptedMatcher: FontMatching {
        let script: Script
        let device: Device

        func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch {
            let (events, continuation) = AsyncStream.makeStream(of: FontMatchEvent.self)
            let device = device
            let script = device.scripts.withLock { $0[family] } ?? script
            device.matches.withLock { $0.append(family) }
            let task = Task {
                continuation.yield(.querying)
                while !device.gate.withLock({ $0 }) {
                    try? await Task.sleep(for: .milliseconds(5))
                    if Task.isCancelled { return }
                }
                let half = FontMatchEvent.downloading(FontDownloadProgress(percent: 50, downloadedBytes: 50, totalBytes: 100))
                switch script {
                case .onDevice:
                    break
                case .downloads, .fails, .stalls, .repeats, .reportsStalls:
                    device.askedToDownload.withLock { $0 = true }
                    guard allowsDownload() else {
                        continuation.yield(.canceled)
                        continuation.finish()
                        return
                    }
                    continuation.yield(.willBeginDownloading)
                    continuation.yield(half)
                }
                switch script {
                case .onDevice, .downloads:
                    device.families.withLock { $0.append(contentsOf: AppleChineseFonts.download(of: family)) }
                    continuation.yield(.didMatch)
                case .fails(let failure):
                    continuation.yield(.didFail(failure))
                case .stalls:
                    try? await Task.sleep(for: .seconds(30))
                    return
                case .repeats, .reportsStalls:
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(10))
                        continuation.yield(script == .repeats ? half : .stalled)
                    }
                    return
                }
                continuation.yield(.didFinish)
                continuation.finish()
            }
            return FontMatch(
                events: events,
                cancel: {
                    device.canceled.withLock { $0 = true }
                    task.cancel()
                    continuation.yield(.canceled)
                    continuation.finish()
                })
        }
    }

    private func downloader(
        _ script: Script, device: Device, network: FontNetwork = .other,
        notifications: NotificationCenter = NotificationCenter(),
        memory: Memory = Memory(),
        policy: FontStallPolicy = FontStallPolicy(waitAfter: .seconds(10), timeout: .seconds(30))
    ) -> FontDownloader {
        FontDownloader(
            matcher: ScriptedMatcher(script: script, device: device),
            familyNames: { device.families.withLock { $0 } },
            resolves: { _ in false },
            network: { network },
            notifications: notifications,
            memory: memory.store,
            stallPolicy: policy)
    }

    /// The remembered families and the reader's family as stored, for one test.
    final class Memory {
        var stored: Set<String>
        var readerFamily: String?

        init(_ remembered: Set<String> = [], readerFamily: String? = nil) {
            stored = remembered
            self.readerFamily = readerFamily
        }

        var store: FontMemory {
            FontMemory(
                load: { self.stored }, save: { self.stored = $0 },
                loadReaderFamily: { self.readerFamily }, saveReaderFamily: { self.readerFamily = $0 })
        }
    }

    /// Says it waits after 40 ms without progress; offline, fails after 150 ms.
    private let quickPolicy = FontStallPolicy(waitAfter: .milliseconds(40), timeout: .milliseconds(150))

    // MARK: - At launch

    @Test func aChosenFamilyOnTheDeviceIsMatchedWithoutTheNetwork() async {
        let device = Device()
        let fonts = downloader(.onDevice, device: device, network: .cellularOnly)
        #expect(fonts.state(of: "Yuppy SC") == .notDownloaded)
        let generation = fonts.generation
        #expect(await fonts.activateAtLaunch(readerFamily: "Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
        #expect(fonts.registered.contains("Yuppy SC"))
        #expect(fonts.generation > generation)
        #expect(!device.askedToDownload.withLock { $0 })
        #expect(fonts.activating.isEmpty)
        #expect(fonts.downloads.isEmpty)
    }

    /// Decision 34: no gating by the kind of network, cellular data included.
    @Test func aPurgedFamilyIsDownloadedAgainOnAnyNetwork() async {
        for network: FontNetwork in [.other, .cellularOnly] {
            let device = Device()
            let fonts = downloader(.downloads, device: device, network: network)
            #expect(await fonts.activateAtLaunch(readerFamily: "Yuppy SC"))
            #expect(device.askedToDownload.withLock { $0 })
            #expect(fonts.state(of: "Yuppy SC") == .onDevice)
            #expect(fonts.failure == nil)
        }
    }

    /// Once the activation downloads, the font list shows it, and the reader's font is not
    /// on the device meanwhile.
    @Test func anActivationThatDownloadsIsShown() async throws {
        let device = Device()
        let fonts = downloader(.stalls, device: device)
        let activation = Task { await fonts.activateAtLaunch(readerFamily: "Libian SC") }
        try await waitUntil { fonts.state(of: "Libian SC") == .downloading(0.5) }
        #expect(fonts.activating.isEmpty)
        fonts.cancel("Libian SC")
        #expect(await activation.value == false)
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
        #expect(fonts.failure == nil)
    }

    /// A tap on the row while the launch is still matching waits for that match, which
    /// the list shows once it downloads, and its failure shows the alert.
    @Test func aTapDuringTheActivationShowsIt() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let fonts = downloader(.fails(.other), device: device)
        let activation = Task { await fonts.activateAtLaunch(readerFamily: "Libian SC") }
        try await waitUntil { fonts.activating.contains("Libian SC") }
        let tap = Task { await fonts.download("Libian SC") }
        try await Task.sleep(for: .milliseconds(30))
        // Still present while the match queries: no ring, no icon.
        #expect(fonts.activating.contains("Libian SC"))
        #expect(fonts.downloads.isEmpty)
        device.gate.withLock { $0 = true }
        #expect(await tap.value == false)
        #expect(await activation.value == false)
        #expect(fonts.failure?.reason == .other)
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.activating.isEmpty)
        #expect(device.matches.withLock { $0 } == ["Libian SC"])
    }

    @Test func aFamilyAlreadyListedIsNotMatched() async {
        let device = Device()
        let fonts = downloader(.stalls, device: device)
        #expect(await fonts.activateAtLaunch(readerFamily: "PingFang SC") == false)
        #expect(fonts.isUsable("PingFang SC"))
        #expect(device.matches.withLock { $0 }.isEmpty)
    }

    // MARK: - What was downloaded before (decision 79)

    /// Each remembered download is matched once, with the download refused: on the device it
    /// is usable again without a tap, and nothing is downloaded.
    @Test func rememberedFamiliesAreMatchedAgainWithoutADownload() async {
        let device = Device()
        let memory = Memory(["Kaiti SC", "Kaiti TC", "STKaiti", "Weibei SC"])
        let fonts = downloader(.onDevice, device: device, network: .offline, memory: memory)
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        #expect(await fonts.activateAtLaunch(readerFamily: nil) == false)
        // One match per download: Kaiti SC brings Kaiti TC and STKaiti.
        #expect(device.matches.withLock { $0 }.sorted() == ["Kaiti SC", "Weibei SC"])
        #expect(!device.askedToDownload.withLock { $0 })
        for family in ["Kaiti SC", "Kaiti TC", "STKaiti", "Weibei SC"] {
            #expect(fonts.state(of: family) == .onDevice)
        }
        #expect(fonts.activating.isEmpty)
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.remembered == ["Kaiti SC", "Kaiti TC", "STKaiti", "Weibei SC"])
        #expect(events.filter { $0.event == .matchStarted }.map(\.trigger) == [.launchRemembered, .launchRemembered])
        let ends = events.filter { $0.event == .matchEnded }
        #expect(ends.map(\.outcome) == [.onDevice, .onDevice])
        #expect(Set(ends.map(\.family)) == [AppleChineseFonts.diagnosticCode(of: "Kaiti SC"), AppleChineseFonts.diagnosticCode(of: "Weibei SC")])
        #expect(ends.allSatisfy { $0.network == .offline && $0.bytes == nil && $0.milliseconds != nil })
    }

    /// The reader's STKaiti, outside the catalog, is matched at launch through Kaiti SC,
    /// whose download brings it, as the reader's font (a download allowed); the families of
    /// that download are remembered from then on.
    @Test func theReadersSTKaitiIsMatchedAtLaunch() async {
        let device = Device()
        let memory = Memory()
        let fonts = downloader(.onDevice, device: device, memory: memory)
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        #expect(fonts.availability(of: "STKaiti") == .notDownloaded)
        #expect(await fonts.activateAtLaunch(readerFamily: "STKaiti"))
        #expect(device.matches.withLock { $0 } == ["Kaiti SC"])
        #expect(fonts.isUsable("STKaiti"))
        #expect(fonts.availability(of: "STKaiti") == .available)
        #expect(fonts.remembered == ["Kaiti SC", "Kaiti TC", "STKaiti"])
        #expect(memory.stored == fonts.remembered)
        #expect(events.map(\.trigger) == [.launchReaderFont, .launchReaderFont])
        #expect(events.last?.outcome == .onDevice)
    }

    /// A remembered family iOS removed: the match refuses the download, the family is
    /// forgotten (on disk too) and its row shows the download icon; the others are matched.
    @Test func aRemovedFamilyIsDroppedAndShowsItsIcon() async {
        let device = Device()
        device.scripts.withLock { $0["Weibei SC"] = .downloads }
        let memory = Memory(["Kaiti SC", "Kaiti TC", "STKaiti", "Weibei SC"])
        let fonts = downloader(.onDevice, device: device, memory: memory)
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        #expect(await fonts.activateAtLaunch(readerFamily: nil) == false)
        #expect(device.askedToDownload.withLock { $0 })
        #expect(!device.families.withLock { $0 }.contains("Weibei SC"))
        #expect(fonts.state(of: "Weibei SC") == .notDownloaded)
        #expect(!fonts.activating.contains("Weibei SC"))
        #expect(fonts.remembered == ["Kaiti SC", "Kaiti TC", "STKaiti"])
        #expect(memory.stored == fonts.remembered)
        #expect(fonts.state(of: "Kaiti SC") == .onDevice)
        #expect(fonts.failure == nil)
        let weibei = events.first { $0.event == .matchEnded && $0.family == AppleChineseFonts.diagnosticCode(of: "Weibei SC") }
        #expect(weibei?.outcome == .neededDownload)
        // The reader's STKaiti, removed with Kaiti: "Not Downloaded", not "Unavailable".
        let removed = downloader(.downloads, device: Device(), memory: Memory(["STKaiti"]))
        removed.record = { _ in }
        #expect(await removed.activateAtLaunch(readerFamily: nil) == false)
        #expect(removed.remembered.isEmpty)
        #expect(removed.availability(of: "STKaiti") == .notDownloaded)
    }

    /// The reader's font, remembered but removed by iOS: the remembered match the launch
    /// started (download refused) is joined by the reader's activation, which lets it
    /// download (decision 34); after it, a match that already refused is followed by a
    /// download. One match each, no second download.
    @Test func theReadersRemovedFontDownloadsAgainThroughTheRememberedMatch() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let fonts = downloader(.downloads, device: device, memory: Memory(["Kaiti SC", "Kaiti TC", "STKaiti"]))
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        let remembered = fonts.activateRemembered()
        let reader = Task { await fonts.activateReaderFont("STKaiti") }
        try await Task.sleep(for: .milliseconds(30))
        device.gate.withLock { $0 = true }
        #expect(await reader.value)
        await remembered.value
        #expect(device.matches.withLock { $0 } == ["Kaiti SC"])
        #expect(fonts.isUsable("STKaiti"))
        #expect(fonts.remembered == ["Kaiti SC", "Kaiti TC", "STKaiti"])
        #expect(events.last?.outcome == .downloaded)
        // Refused before the reader's activation came: it downloads with a match of its own.
        let later = Device()
        let refused = downloader(.downloads, device: later, memory: Memory(["Kaiti SC", "Kaiti TC", "STKaiti"]))
        refused.record = { _ in }
        await refused.activateRemembered().value
        #expect(refused.remembered.isEmpty)
        #expect(await refused.activateReaderFont("STKaiti"))
        #expect(later.matches.withLock { $0 } == ["Kaiti SC", "Kaiti SC"])
        #expect(refused.remembered == ["Kaiti SC", "Kaiti TC", "STKaiti"])
    }

    /// Until the launch's match ends, a remembered family counts as present: from the start
    /// of the process, with no ring and no "Not Downloaded".
    @Test func noFlashWhileMatching() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let fonts = downloader(.onDevice, device: device, memory: Memory(["Kaiti SC", "Kaiti TC", "STKaiti"]))
        #expect(fonts.activating == ["Kaiti SC", "Kaiti TC", "STKaiti"])
        #expect(fonts.availability(of: "STKaiti") == .available)
        let launch = Task { await fonts.activateAtLaunch(readerFamily: "STKaiti") }
        try await waitUntil { device.matches.withLock { $0 } == ["Kaiti SC"] }
        try await Task.sleep(for: .milliseconds(30))
        #expect(fonts.activating.isSuperset(of: ["Kaiti SC", "Kaiti TC", "STKaiti"]))
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.availability(of: "STKaiti") == .available)
        #expect(!fonts.isUsable("STKaiti"))
        device.gate.withLock { $0 = true }
        #expect(await launch.value)
        #expect(fonts.activating.isEmpty)
        #expect(fonts.isUsable("STKaiti"))
    }

    /// A tap on a row the launch is making usable again is not needed, and if it comes it
    /// waits for that match (started at once when it was still queued) and ends on the
    /// device with no download (the font is then chosen, `AppModel.downloadFont`).
    @Test func aTapDuringTheLaunchMatchJustWaitsForIt() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let fonts = downloader(.onDevice, device: device, memory: Memory(["Kaiti SC", "Kaiti TC", "Weibei SC"]))
        let launch = Task { await fonts.activateAtLaunch(readerFamily: nil) }
        // One at a time: Weibei SC waits for Kaiti SC.
        try await waitUntil { device.matches.withLock { $0 } == ["Kaiti SC"] }
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.matches.withLock { $0 } == ["Kaiti SC"])
        let tap = Task { await fonts.download("Weibei SC") }
        // The tap starts it out of turn.
        try await waitUntil { device.matches.withLock { $0 } == ["Kaiti SC", "Weibei SC"] }
        // Kaiti TC comes with the launch's match of Kaiti SC.
        let siblingTap = Task { await fonts.download("Kaiti TC") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.activating.isSuperset(of: ["Kaiti TC", "Weibei SC"]))
        device.gate.withLock { $0 = true }
        #expect(await tap.value)
        #expect(await siblingTap.value)
        _ = await launch.value
        #expect(device.matches.withLock { $0 }.sorted() == ["Kaiti SC", "Weibei SC"])
        #expect(!device.askedToDownload.withLock { $0 })
        #expect(fonts.state(of: "Weibei SC") == .onDevice)
        #expect(fonts.state(of: "Kaiti TC") == .onDevice)
    }

    /// A tap during the launch's match of a family iOS removed lets that match download it.
    @Test func aTapDuringTheLaunchMatchOfARemovedFamilyDownloadsIt() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let fonts = downloader(.downloads, device: device, memory: Memory(["Weibei SC"]))
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        let launch = Task { await fonts.activateAtLaunch(readerFamily: nil) }
        try await waitUntil { !device.matches.withLock { $0 }.isEmpty }
        let tap = Task { await fonts.download("Weibei SC") }
        try await Task.sleep(for: .milliseconds(30))
        device.gate.withLock { $0 = true }
        #expect(await tap.value)
        _ = await launch.value
        #expect(device.matches.withLock { $0 } == ["Weibei SC"])
        #expect(fonts.state(of: "Weibei SC") == .onDevice)
        #expect(fonts.remembered == ["Weibei SC"])
        #expect(events.last?.outcome == .downloaded)
        #expect(events.last?.bytes == 100)
    }

    /// A tap's download is remembered with the families its download brings; the next
    /// process starts with them present.
    @Test func aDownloadIsRememberedForTheNextProcess() async {
        let device = Device()
        let memory = Memory()
        let fonts = downloader(.downloads, device: device, memory: memory)
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        #expect(await fonts.download("Songti SC"))
        #expect(fonts.remembered == ["Songti SC", "Songti TC", "STSong"])
        #expect(events.map(\.event) == [.matchStarted, .matchEnded])
        #expect(events.map(\.trigger) == [.tap, .tap])
        #expect(events.last?.outcome == .downloaded)
        let next = downloader(.onDevice, device: Device(), memory: memory)
        #expect(next.activating == ["Songti SC", "Songti TC", "STSong"])
    }

    /// The app keeps them in its defaults, like its other preferences, with the reader's
    /// family.
    @Test func theAppKeepsThemInItsDefaults() throws {
        let suite = "FontActivationTests.memory"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = FontMemory.defaults(defaults)
        #expect(memory.load().isEmpty)
        #expect(memory.loadReaderFamily() == nil)
        memory.save(["Weibei SC", "Kaiti SC"])
        memory.saveReaderFamily("STKaiti")
        #expect(defaults.stringArray(forKey: FontMemory.key) == ["Kaiti SC", "Weibei SC"])
        #expect(defaults.string(forKey: FontMemory.readerKey) == "STKaiti")
        #expect(FontMemory.defaults(defaults).load() == ["Kaiti SC", "Weibei SC"])
        #expect(FontMemory.defaults(defaults).loadReaderFamily() == "STKaiti")
        memory.saveReaderFamily(nil)
        #expect(defaults.object(forKey: FontMemory.readerKey) == nil)
    }

    // MARK: - The reader's font first (decision 79)

    /// The launch matches one remembered download at a time, the reader's (as the last
    /// process left it) first; the reader's Traditional face joins its download's match
    /// instead of running a second one. The others count as present while they wait.
    @Test func theReadersDownloadIsMatchedFirstOneAtATime() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let remembered: Set<String> = [
            "Baoli SC", "Baoli TC", "Hannotate SC", "Hannotate TC", "Heiti SC", "Heiti TC", "Kaiti SC", "Kaiti TC", "STKaiti",
            "Yuanti SC", "Yuanti TC",
        ]
        let fonts = downloader(.onDevice, device: device, memory: Memory(remembered, readerFamily: "Yuanti TC"))
        let launch = fonts.activateRemembered()
        try await waitUntil { !device.matches.withLock { $0 }.isEmpty }
        let reader = Task { await fonts.activateReaderFont("Yuanti TC") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.matches.withLock { $0 } == ["Yuanti SC"])
        #expect(fonts.activating == remembered)
        device.gate.withLock { $0 = true }
        #expect(await reader.value)
        await launch.value
        #expect(device.matches.withLock { $0 } == ["Yuanti SC", "Baoli SC", "Hannotate SC", "Heiti SC", "Kaiti SC"])
        #expect(!device.askedToDownload.withLock { $0 })
        #expect(fonts.activating.isEmpty)
    }

    /// With no reader's family kept (the first launch of this build) or another one, the
    /// reader's activation starts its download's match at once, out of turn: it waits only for
    /// the match under way. Its family is kept, and the next launch matches it first.
    @Test func theReadersFontGoesAheadOfTheQueue() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let memory = Memory(["Baoli SC", "Baoli TC", "Hannotate SC", "Hannotate TC", "Weibei SC"])
        let fonts = downloader(.onDevice, device: device, memory: memory)
        let launch = fonts.activateRemembered()
        try await waitUntil { device.matches.withLock { $0 } == ["Baoli SC"] }
        let reader = Task { await fonts.activateReaderFont("Weibei SC") }
        try await waitUntil { device.matches.withLock { $0 } == ["Baoli SC", "Weibei SC"] }
        device.gate.withLock { $0 = true }
        #expect(await reader.value)
        await launch.value
        #expect(device.matches.withLock { $0 } == ["Baoli SC", "Weibei SC", "Hannotate SC"])
        #expect(memory.readerFamily == "Weibei SC")
        // The next launch: Weibei SC first.
        let next = Device()
        await downloader(.onDevice, device: next, memory: memory).activateRemembered().value
        #expect(next.matches.withLock { $0 } == ["Weibei SC", "Baoli SC", "Hannotate SC"])
        // A family kept that is not the reader's any more downloads nothing: its match refuses.
        let removed = Device()
        removed.scripts.withLock { $0["Weibei SC"] = .downloads }
        let stale = downloader(.onDevice, device: removed, memory: memory)
        stale.record = { _ in }
        #expect(await stale.activateAtLaunch(readerFamily: nil) == false)
        #expect(removed.matches.withLock { $0 }.first == "Weibei SC")
        #expect(!removed.families.withLock { $0 }.contains("Weibei SC"))
        #expect(!stale.remembered.contains("Weibei SC"))
        #expect(memory.readerFamily == nil)
    }

    // MARK: - The catalog probe (decision 79)

    /// The update from a build that remembered nothing: the fonts downloaded under it are
    /// found by the probe after the reader's font, each download matched once in the list's
    /// order with the download refused. Those on the device show no icon and are remembered;
    /// the others keep their icon; nothing is downloaded or forgotten. The log has what was
    /// found and one line for the probe.
    @Test func fontsOnTheDeviceAreFoundWithNothingRemembered() async throws {
        let device = Device()
        device.scripts.withLock { $0 = ["Kaiti SC": .onDevice, "Weibei SC": .onDevice] }
        let memory = Memory()
        let fonts = downloader(.downloads, device: device, memory: memory)
        var events: [FontDiagnostic] = []
        fonts.record = { events.append($0) }
        #expect(fonts.state(of: "Weibei SC") == .notDownloaded)
        #expect(await fonts.activateAtLaunch(readerFamily: "STKaiti"))
        #expect(device.matches.withLock { $0 } == ["Kaiti SC"])
        await fonts.probeCatalog().value
        var expected: [String] = []
        for font in AppleChineseFonts.all {
            let lead = AppleChineseFonts.download(of: font.family)[0]
            if !["PingFang SC", "Kaiti SC"].contains(lead), !expected.contains(lead) { expected.append(lead) }
        }
        let probed = Array(device.matches.withLock { $0 }.dropFirst())
        #expect(probed == expected)
        #expect(probed.count == 19)
        #expect(probed.prefix(3) == ["Songti SC", "STFangsong", "Yuanti SC"])
        #expect(fonts.state(of: "Weibei SC") == .onDevice)
        #expect(fonts.availability(of: "Weibei SC") == .available)
        #expect(fonts.remembered == ["Kaiti SC", "Kaiti TC", "STKaiti", "Weibei SC"])
        #expect(memory.stored == fonts.remembered)
        for family in ["Yuppy SC", "Weibei TC", "Songti TC", "STSong"] {
            #expect(fonts.state(of: family) == .notDownloaded)
            #expect(!device.families.withLock { $0 }.contains(family))
        }
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.failure == nil)
        #expect(!events.contains { $0.outcome == .downloaded })
        let probe = events.filter { $0.trigger == .launchProbe }
        #expect(probe.map(\.event) == [.matchEnded, .probeEnded])
        #expect(probe.first?.family == AppleChineseFonts.diagnosticCode(of: "Weibei SC"))
        #expect(probe.first?.outcome == .onDevice)
        #expect(probe.last?.probed == 19)
        #expect(probe.last?.found == 1)
        #expect(probe.last?.milliseconds != nil)
        // Once per process.
        await fonts.probeCatalog().value
        #expect(device.matches.withLock { $0 }.count == 20)
    }

    /// The probe passes over what the launch matched already (remembered, usable, the
    /// reader's), and one a tap made usable or is matching meanwhile.
    @Test func theProbeSkipsWhatIsKnown() async throws {
        let device = Device()
        device.scripts.withLock { $0 = ["Weibei SC": .onDevice, "Weibei TC": .onDevice, "Kaiti TC": .onDevice] }
        let fonts = downloader(.downloads, device: device, memory: Memory(["Weibei SC"]))
        fonts.record = { _ in }
        #expect(await fonts.activateAtLaunch(readerFamily: "Kaiti TC"))
        #expect(device.matches.withLock { $0 } == ["Weibei SC", "Kaiti TC"])
        device.gate.withLock { $0 = false }
        let probe = fonts.probeCatalog()
        try await waitUntil { device.matches.withLock { $0 }.count == 3 }
        // A tap on a row the probe has not reached: its own download, shown at once.
        let tap = Task { await fonts.download("Yuppy SC") }
        try await waitUntil { fonts.state(of: "Yuppy SC") == .downloading(0) }
        device.gate.withLock { $0 = true }
        #expect(await tap.value)
        await probe.value
        let matches = device.matches.withLock { $0 }
        #expect(matches.filter { $0 == "Yuppy SC" }.count == 1)
        #expect(!matches.dropFirst(2).contains("Weibei SC"))
        #expect(!matches.dropFirst(2).contains("Kaiti SC"))
        #expect(matches.filter { AppleChineseFonts.download(of: "Kaiti SC").contains($0) } == ["Kaiti TC"])
        #expect(fonts.state(of: "Weibei TC") == .onDevice)
        #expect(fonts.remembered.isSuperset(of: ["Weibei SC", "Weibei TC", "Kaiti SC", "Yuppy SC"]))
    }

    // MARK: - The list

    @Test func aFontsChangedNotificationRefreshesTheList() async throws {
        let device = Device()
        let center = NotificationCenter()
        let fonts = downloader(.onDevice, device: device, notifications: center)
        let generation = fonts.generation
        device.families.withLock { $0.append("Libian SC") }
        center.post(name: Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String), object: nil)
        try await waitUntil { fonts.generation > generation }
        #expect(fonts.registered.contains("Libian SC"))
        #expect(fonts.state(of: "Libian SC") == .onDevice)
    }

    // MARK: - A download on a tap

    @Test func aDownloadEndsOnTheDevice() async {
        let device = Device()
        let fonts = downloader(.downloads, device: device, network: .cellularOnly)
        // The tap's download ignores the network: the user asked for it.
        #expect(await fonts.download("Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.activity.isEmpty)
    }

    @Test func cancelLeavesNoTrace() async throws {
        let device = Device()
        let fonts = downloader(.stalls, device: device)
        let download = Task { await fonts.download("Libian SC") }
        try await waitUntil { fonts.state(of: "Libian SC") == .downloading(0.5) }
        fonts.cancel("Libian SC")
        #expect(await download.value == false)
        #expect(device.canceled.withLock { $0 })
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
        #expect(fonts.failure == nil)
    }

    /// Offline, no progress for the timeout fails as the connection.
    @Test func offlineNoProgressIsAConnectionFailure() async {
        let device = Device()
        let fonts = downloader(.stalls, device: device, network: .offline, policy: quickPolicy)
        #expect(await fonts.download("Libian SC") == false)
        #expect(fonts.failure?.family == "Libian SC")
        #expect(fonts.failure?.reason == .connection)
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
    }

    /// Steps that repeat the same numbers, or stalls, are not progress: offline, they do not
    /// put the timeout off (before, each step did).
    @Test func repeatsAndStallsAreNoProgress() async {
        for script: Script in [.repeats, .reportsStalls] {
            let device = Device()
            let fonts = downloader(script, device: device, network: .offline, policy: quickPolicy)
            #expect(await fonts.download("Libian SC") == false)
            #expect(fonts.failure?.reason == .connection)
            #expect(device.canceled.withLock { $0 })
        }
    }

    /// Decision 32: on Wi-Fi a download that sends only stalls is iOS downloading an asset
    /// (CoreText counts no bytes until it is done). It is not canceled (before, 30 s without
    /// a step canceled it as a connection failure); its row gives the size and no wait; it
    /// ends when iOS ends it or the user cancels.
    @Test func onWiFiStallsAreADownloadUnderWay() async throws {
        let device = Device()
        let fonts = downloader(.reportsStalls, device: device, network: .other, policy: quickPolicy)
        let download = Task { await fonts.download("Libian SC") }
        try await waitUntil { fonts.activity["Libian SC"]?.isTransferring == true }
        try await Task.sleep(for: .milliseconds(400))
        #expect(fonts.state(of: "Libian SC") == .downloading(0.5))
        #expect(fonts.activity["Libian SC"] == FontDownloadActivity(totalBytes: 100, isTransferring: true))
        #expect(!device.canceled.withLock { $0 })
        fonts.cancel("Libian SC")
        #expect(await download.value == false)
        #expect(fonts.failure == nil)
        #expect(fonts.activity.isEmpty)
    }

    /// On cellular data only, iOS holds the download for Wi-Fi; in Low Data Mode, until it is
    /// off: the row says so, and the download waits (no timeout) until the user cancels.
    @Test func whereIOSHoldsTheDownloadTheRowSaysSo() async throws {
        let cases: [(FontNetwork, FontDownloadWait)] = [(.cellularOnly, .wifi), (.lowDataMode, .lowDataModeOff)]
        for (network, wait) in cases {
            let device = Device()
            let fonts = downloader(.reportsStalls, device: device, network: network, policy: quickPolicy)
            let download = Task { await fonts.download("Libian SC") }
            try await waitUntil { fonts.activity["Libian SC"]?.wait == wait }
            try await Task.sleep(for: .milliseconds(400))
            #expect(fonts.state(of: "Libian SC") == .downloading(0.5))
            #expect(!device.canceled.withLock { $0 })
            fonts.cancel("Libian SC")
            #expect(await download.value == false)
            #expect(fonts.failure == nil)
            #expect(fonts.activity.isEmpty)
        }
    }

    @Test func failuresAreReported() async {
        let device = Device()
        let offline = downloader(.fails(.connection), device: device)
        #expect(await offline.download("Libian SC") == false)
        #expect(offline.failure?.reason == .connection)
        let service = downloader(.fails(.other), device: device)
        #expect(await service.download("Libian SC") == false)
        #expect(service.failure?.reason == .other)
        // A service error while the device is offline is the connection's.
        let noPath = downloader(.fails(.other), device: device, network: .offline)
        #expect(await noPath.download("Libian SC") == false)
        #expect(noPath.failure?.reason == .connection)
        // Any failure on cellular data only or in Low Data Mode: iOS would not download.
        for failure: FontDownloadFailure in [.connection, .other, .notFound] {
            let cellular = downloader(.fails(failure), device: device, network: .cellularOnly)
            #expect(await cellular.download("Libian SC") == false)
            #expect(cellular.failure?.reason == .wifiRequired)
            let lowData = downloader(.fails(failure), device: device, network: .lowDataMode)
            #expect(await lowData.download("Libian SC") == false)
            #expect(lowData.failure?.reason == .lowDataMode)
        }
    }

    // MARK: - The catalog and the sections

    /// The families outside the catalog map to the catalog family whose download brings
    /// them (decision 79; the iOS 27.2 font catalog).
    @Test func theCompanionMap() {
        #expect(AppleChineseFonts.catalogFamily(for: "STKaiti") == "Kaiti SC")
        #expect(AppleChineseFonts.catalogFamily(for: "STSong") == "Songti SC")
        #expect(AppleChineseFonts.catalogFamily(for: "Kaiti TC") == "Kaiti TC")
        #expect(AppleChineseFonts.catalogFamily(for: "Weibei SC") == "Weibei SC")
        #expect(AppleChineseFonts.catalogFamily(for: "Helvetica") == nil)
        #expect(AppleChineseFonts.download(of: "Kaiti SC") == ["Kaiti SC", "Kaiti TC", "STKaiti"])
        #expect(AppleChineseFonts.download(of: "STKaiti") == ["Kaiti SC", "Kaiti TC", "STKaiti"])
        #expect(AppleChineseFonts.download(of: "Weibei SC") == ["Weibei SC"])
        #expect(AppleChineseFonts.appleFont(family: "STKaiti")?.family == "STKaiti")
        #expect(AppleChineseFonts.font(family: "STKaiti") == nil)
        // Each download leads with a catalog family; no family is in two.
        let grouped = AppleChineseFonts.downloads.flatMap(\.self)
        #expect(Set(grouped).count == grouped.count)
        #expect(AppleChineseFonts.downloads.allSatisfy { AppleChineseFonts.font(family: $0[0]) != nil })
        // The log's codes: frozen, one per family, catalog and companions.
        #expect(AppleChineseFonts.diagnosticCode(of: "PingFang SC") == 1)
        #expect(AppleChineseFonts.diagnosticCode(of: "Kaiti SC") == 3)
        #expect(AppleChineseFonts.diagnosticCode(of: "Yuppy TC") == 33)
        #expect(AppleChineseFonts.diagnosticCode(of: "STKaiti") == 34)
        #expect(AppleChineseFonts.diagnosticCode(of: "Helvetica") == 0)
        #expect(Set(AppleChineseFonts.diagnosticOrder).count == AppleChineseFonts.diagnosticOrder.count)
        let named = AppleChineseFonts.all + AppleChineseFonts.companions
        #expect(named.allSatisfy { AppleChineseFonts.diagnosticCode(of: $0.family) > 0 })
    }

    @Test func theCatalog() {
        #expect(AppleChineseFonts.simplified.count == 16)
        #expect(AppleChineseFonts.traditional.count == 17)
        #expect(Set(AppleChineseFonts.all.map(\.family)).count == AppleChineseFonts.all.count)
        #expect(AppleChineseFonts.font(family: "Yuppy SC")?.script == .simplified)
        #expect(AppleChineseFonts.font(family: "Kaiti TC")?.script == .traditional)
        // Not in the iOS 27 catalog (the probe).
        #expect(AppleChineseFonts.font(family: "BiauKai") == nil)
        #expect(AppleChineseFonts.font(family: "Helvetica") == nil)
    }

    @Test func aFamilysScriptFromItsLanguages() {
        #expect(InstalledFontFamily.script(languages: ["en", "fr"]) == nil)
        #expect(InstalledFontFamily.script(languages: ["zh-Hans", "en"]) == .simplified)
        #expect(InstalledFontFamily.script(languages: ["zh-Hant"]) == .traditional)
        #expect(InstalledFontFamily.script(languages: ["zh-TW"]) == .traditional)
        #expect(InstalledFontFamily.script(languages: ["zh-HK", "zh"]) == .traditional)
        #expect(InstalledFontFamily.script(languages: ["zh"]) == .simplified)
        // Both: under Simplified.
        #expect(InstalledFontFamily.script(languages: ["zh-Hans", "zh-Hant"]) == .simplified)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
