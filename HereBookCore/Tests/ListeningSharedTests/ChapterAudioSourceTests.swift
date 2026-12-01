import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningShared

/// Play First (requests-6 decision 51; FINAL v4, C2, C5, C6 before it):
/// `ChapterAudio.source(forSentence:order:cloudCanPlay:previous:)` and the `cloudCanPlay`
/// mapping.
@Suite struct ChapterAudioSourceTests {
    static let current = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3", serverRate: "1.50")
    static let sameVoiceOtherSpeed = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3", serverRate: "1.20")
    static let otherVoiceSameSpeed = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3", serverRate: "1.50")
    static let otherVoiceOtherSpeed = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3")
    static let chapter = ChapterKey(bookID: "b", chapterIndex: 0)

    /// The orders the tests name.
    static let defaultOrder = PlayFirstOrder.default
    static let downloadsFirst = PlayFirstOrder([.downloads, .current, .buffer])
    static let bufferFirst = PlayFirstOrder([.buffer, .current, .downloads])

    /// Every order of the three sources.
    static let allOrders: [PlayFirstOrder] = {
        let all = PlaybackSource.allCases
        var result: [PlayFirstOrder] = []
        for a in all { for b in all where b != a { for c in all where c != a && c != b { result.append(PlayFirstOrder([a, b, c])) } } }
        return result
    }()

    /// 24 sentences of ten characters; sentence 2 has nothing to say.
    static let sentences: [TTSSentence] = (0..<24).map { index in
        TTSSentence(
            sentence: Sentence(range: index * 10..<index * 10 + 10, paragraphIndex: 0),
            ttsText: index == 2 ? "" : "句子\(index)")
    }

    static func piece(_ range: Range<Int>, voice: VoiceFingerprint) -> StoredPiece {
        let entries = range.filter { !sentences[$0].isSkipped }.map {
            StoredPiece.SentenceEntry(utf16Range: sentences[$0].sentence.range, hash: sentences[$0].hash!)
        }
        return StoredPiece(
            bookID: "b", chapterIndex: 0, utf16Range: range.lowerBound * 10..<range.upperBound * 10, sentences: entries,
            fingerprint: voice, duration: Double(entries.count), byteCount: 100, createdAt: Date(timeIntervalSince1970: 0))
    }

    static func coverage(_ voice: VoiceFingerprint, _ ranges: [Range<Int>]) -> CoverageMap {
        CoverageMap(chapterIndex: 0, fingerprint: voice, sentences: sentences, pieces: ranges.map { piece($0, voice: voice) })
    }

    static func voice(_ voice: VoiceFingerprint, _ ranges: [Range<Int>], servesOnly: [Range<Int>]? = nil) -> VoiceCoverage {
        VoiceCoverage(configID: voice.voice, fingerprint: voice, coverage: coverage(voice, ranges), servesOnly: servesOnly)
    }

    static func download(
        _ id: String, _ voice: VoiceFingerprint, _ ranges: [Range<Int>], madeAt: TimeInterval = 0
    ) -> SourcedCoverage {
        SourcedCoverage(
            origin: .download(DownloadID(rawValue: id)), configID: voice.voice, fingerprint: voice, voiceName: voice.voice,
            speed: Double(voice.serverRate ?? "1") ?? 1, madeAt: Date(timeIntervalSince1970: madeAt),
            coverage: coverage(voice, ranges))
    }

    /// The Short-term Buffer of `voice`; the tests name it by its voice and speed.
    static func buffer(_ voice: VoiceFingerprint, _ ranges: [Range<Int>], madeAt: TimeInterval = 0) -> SourcedCoverage {
        SourcedCoverage(
            origin: .buffer, configID: voice.voice, fingerprint: voice, voiceName: voice.voice,
            speed: Double(voice.serverRate ?? "1") ?? 1, madeAt: Date(timeIntervalSince1970: madeAt),
            coverage: coverage(voice, ranges))
    }

    static func audio(
        voices: [VoiceCoverage] = [voice(current, [])], fallbacks: [SourcedCoverage], localOnly: [Range<Int>] = []
    ) -> ChapterAudio {
        ChapterAudio(
            chapter: chapter, sentences: sentences, voices: voices, arriving: [], localOnly: localOnly, revision: 1,
            fallbacks: fallbacks)
    }

    enum Kind: Equatable {
        case current, download(String), buffer(String), skipped, localOnly, missing(afterGrace: String?)
    }

    /// A fallback's name: a download's id, or "buffer:<voice> <speed>".
    static func name(_ fallback: SourcedCoverage) -> String {
        fallback.downloadID?.rawValue ?? "buffer:\(fallback.voiceName) \(fallback.fingerprint.serverRate ?? "1")"
    }

    static func kind(_ source: PlayFirstSource, in audio: ChapterAudio) -> Kind {
        switch source {
        case .current: return .current
        case .fallback(let placement):
            let fallback = audio.fallbacks[placement.fallbackIndex]
            return fallback.downloadID == nil ? .buffer(name(fallback)) : .download(name(fallback))
        case .skipped: return .skipped
        case .localOnly: return .localOnly
        case .missing(let after): return .missing(afterGrace: after.map { name(audio.fallbacks[$0.fallbackIndex]) })
        }
    }

    static func choose(
        _ audio: ChapterAudio, _ index: Int, _ order: PlayFirstOrder, cloud: Bool, previous: PlayedSource? = nil,
        onDevice: Bool = false
    ) -> Kind {
        kind(audio.source(
            forSentence: index, order: order, cloudCanPlay: cloud, previous: previous, onDeviceVoiceChosen: onDevice),
             in: audio)
    }

    // MARK: Current

    @Test func currentPlaysCurrentAudioFirstWhateverIsDownloaded() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<4])],
            fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10]), Self.buffer(Self.otherVoiceSameSpeed, [0..<10])])
        #expect(Self.choose(audio, 1, Self.defaultOrder, cloud: true) == .current)
        #expect(Self.choose(audio, 1, Self.defaultOrder, cloud: false) == .current)
        #expect(Self.choose(audio, 2, Self.defaultOrder, cloud: true) == .skipped)
    }

    /// Decision 51's confirmation: with Current first, a download made with the current
    /// voice and speed is current audio (its pieces are the current voice's coverage), so
    /// it plays as Current, whatever else covers the sentence.
    @Test func aDownloadOfTheCurrentVoiceAndSpeedPlaysAsCurrent() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<10])],
            fallbacks: [Self.download("mine", Self.current, [0..<10]), Self.buffer(Self.otherVoiceSameSpeed, [0..<10])])
        for index in [0, 5, 9] {
            #expect(Self.choose(audio, index, Self.defaultOrder, cloud: true) == .current)
            #expect(Self.choose(audio, index, Self.defaultOrder, cloud: false) == .current)
        }
        // Downloads first: the same audio, as the download's (the exact match ranks first).
        #expect(Self.choose(audio, 5, Self.downloadsFirst, cloud: true) == .download("mine"))
    }

    @Test func theDefaultWaitsWhileTheCloudCanPlayThenTheBufferAfterTheGrace() {
        let audio = Self.audio(fallbacks: [
            Self.buffer(Self.sameVoiceOtherSpeed, [0..<10]), Self.download("d", Self.otherVoiceSameSpeed, [5..<15]),
        ])
        // Fresh start, or after current audio: wait for the cloud; the buffer after the grace.
        #expect(Self.choose(audio, 5, Self.defaultOrder, cloud: true) == .missing(afterGrace: "buffer:zh-CN-XiaoxiaoNeural 1.20"))
        #expect(Self.choose(audio, 5, Self.defaultOrder, cloud: true, previous: .current)
            == .missing(afterGrace: "buffer:zh-CN-XiaoxiaoNeural 1.20"))
        // Only the download covers: it after the grace.
        #expect(Self.choose(audio, 12, Self.defaultOrder, cloud: true) == .missing(afterGrace: "d"))
        // Nothing covers: wait as today, the on-device voice after the grace.
        #expect(Self.choose(audio, 18, Self.defaultOrder, cloud: true) == .missing(afterGrace: nil))
    }

    @Test func theCloudCantPlayTakesTheBufferOrTheDownloadAtOnceInOrder() {
        let audio = Self.audio(fallbacks: [
            Self.buffer(Self.sameVoiceOtherSpeed, [0..<10]), Self.download("d", Self.otherVoiceSameSpeed, [5..<15]),
        ])
        #expect(Self.choose(audio, 5, Self.defaultOrder, cloud: false) == .buffer("buffer:zh-CN-XiaoxiaoNeural 1.20"))
        #expect(Self.choose(audio, 5, PlayFirstOrder([.current, .downloads, .buffer]), cloud: false) == .download("d"))
        #expect(Self.choose(audio, 12, Self.defaultOrder, cloud: false) == .download("d"))
        // Nothing covers: as today.
        #expect(Self.choose(audio, 18, Self.defaultOrder, cloud: false) == .missing(afterGrace: nil))
    }

    @Test func excludedSentencesTakeAFallbackWithoutWaiting() {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])], localOnly: [5..<7, 15..<16])
        #expect(Self.choose(audio, 5, Self.defaultOrder, cloud: true) == .download("d"))
        #expect(Self.choose(audio, 15, Self.defaultOrder, cloud: true) == .localOnly)
    }

    /// The failover parts of a download play as current audio where their voice is current
    /// at this speed: a lower voice where a range was handed on to it.
    @Test func failoverPartsCountAsCurrentWhereHandedOn() {
        // The download started with Xiaoxiao 1.5x and moved to Yunxi 1.5x at sentence 6.
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<6]), Self.voice(Self.otherVoiceSameSpeed, [6..<12], servesOnly: [6..<12])],
            fallbacks: [
                Self.download("d", Self.current, [0..<6]), Self.download("d", Self.otherVoiceSameSpeed, [6..<12]),
            ])
        for index in [0, 5, 6, 11] {
            #expect(Self.choose(audio, index, Self.defaultOrder, cloud: true) == .current)
            #expect(Self.choose(audio, index, Self.defaultOrder, cloud: false) == .current)
        }
        // Under Downloads the same audio plays, as the download's.
        #expect(Self.choose(audio, 6, Self.downloadsFirst, cloud: true) == .download("d"))
    }

    /// requests-6 §3.2: a lower voice is Current only in the ranges handed on to it;
    /// elsewhere its audio is not Current (the scheduler lists it as the buffer).
    @Test func servesOnlyLimitsAHandedOnVoice() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<4]), Self.voice(Self.otherVoiceSameSpeed, [0..<20], servesOnly: [10..<14])],
            fallbacks: [Self.buffer(Self.otherVoiceSameSpeed, [4..<10])])
        #expect(Self.choose(audio, 2 + 1, Self.defaultOrder, cloud: true) == .current)
        #expect(Self.choose(audio, 6, Self.defaultOrder, cloud: true) == .missing(afterGrace: "buffer:zh-CN-YunxiNeural 1.50"))
        #expect(Self.choose(audio, 11, Self.defaultOrder, cloud: true) == .current)
        #expect(Self.choose(audio, 16, Self.defaultOrder, cloud: true) == .missing(afterGrace: nil))
        #expect(audio.voices[1].serves(13) && !audio.voices[1].serves(14) && audio.voices[0].serves(23))
    }

    // MARK: Sources above Current

    @Test func downloadsFirstPlaysACoveringDownloadEvenOnline() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<4])], fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [2..<10])])
        #expect(Self.choose(audio, 3, Self.downloadsFirst, cloud: true) == .download("d"))
        #expect(Self.choose(audio, 3, Self.downloadsFirst, cloud: false) == .download("d"))
        // Before the download: current audio; past it: Current with its grace; then on-device.
        #expect(Self.choose(audio, 1, Self.downloadsFirst, cloud: true) == .current)
        #expect(Self.choose(audio, 12, Self.downloadsFirst, cloud: true) == .missing(afterGrace: nil))
        #expect(Self.choose(audio, 12, Self.downloadsFirst, cloud: false) == .missing(afterGrace: nil))
    }

    @Test func bufferAboveCurrentPlaysTheBufferOnline() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<4])], fallbacks: [Self.buffer(Self.sameVoiceOtherSpeed, [2..<10])])
        #expect(Self.choose(audio, 3, Self.bufferFirst, cloud: true) == .buffer("buffer:zh-CN-XiaoxiaoNeural 1.20"))
        #expect(Self.choose(audio, 1, Self.bufferFirst, cloud: true) == .current)
        #expect(Self.choose(audio, 12, Self.bufferFirst, cloud: true) == .missing(afterGrace: nil))
    }

    /// Every order of the three sources: a sentence the buffer and a download both cover,
    /// one only the download covers, one current audio covers, and one nothing covers.
    @Test(arguments: allOrders) func everyOrder(_ order: PlayFirstOrder) {
        let buffer = "buffer:zh-CN-XiaoxiaoNeural 1.20"
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [20..<22])],
            fallbacks: [Self.buffer(Self.sameVoiceOtherSpeed, [0..<10]), Self.download("d", Self.otherVoiceSameSpeed, [5..<15])])
        func named(_ source: PlaybackSource) -> Kind { source == .buffer ? .buffer(buffer) : .download("d") }
        func afterGrace(_ source: PlaybackSource) -> String { source == .buffer ? buffer : "d" }
        let above = order.above(.current)
        let below = order.below(.current)
        // Both cover sentence 6.
        if let first = above.first {
            #expect(Self.choose(audio, 6, order, cloud: true) == named(first))
            #expect(Self.choose(audio, 6, order, cloud: false) == named(first))
        } else {
            #expect(Self.choose(audio, 6, order, cloud: true) == .missing(afterGrace: afterGrace(below[0])))
            #expect(Self.choose(audio, 6, order, cloud: false) == named(below[0]))
            #expect(Self.choose(audio, 6, order, cloud: true, previous: .onDevice) == named(below[0]))
        }
        // Only the download covers sentence 12.
        if above.contains(.downloads) {
            #expect(Self.choose(audio, 12, order, cloud: true) == .download("d"))
        } else {
            #expect(Self.choose(audio, 12, order, cloud: true) == .missing(afterGrace: "d"))
            #expect(Self.choose(audio, 12, order, cloud: false) == .download("d"))
        }
        // Current audio covers 21; nothing else does.
        #expect(Self.choose(audio, 21, order, cloud: true) == .current)
        #expect(Self.choose(audio, 21, order, cloud: false) == .current)
        // Nothing covers 17.
        #expect(Self.choose(audio, 17, order, cloud: true) == .missing(afterGrace: nil))
        // The no-re-wait rule follows the order.
        #expect(PlayedSource.buffer.isLowerSource(in: order) == order.ranks(.current, above: .buffer))
        #expect(PlayedSource.download.isLowerSource(in: order) == order.ranks(.current, above: .downloads))
    }

    @Test func theOrderWithinAFallbackSource() {
        // Same voice first, then same speed, then newest.
        let all = [
            Self.download("otherVoiceOtherSpeed", Self.otherVoiceOtherSpeed, [0..<10], madeAt: 50),
            Self.download("otherVoiceSameSpeed", Self.otherVoiceSameSpeed, [0..<10], madeAt: 40),
            Self.download("sameVoiceOld", Self.sameVoiceOtherSpeed, [0..<10], madeAt: 10),
            Self.download("sameVoiceNew", Self.sameVoiceOtherSpeed, [0..<10], madeAt: 20),
        ]
        #expect(Self.choose(Self.audio(fallbacks: all), 3, Self.downloadsFirst, cloud: true) == .download("sameVoiceNew"))
        #expect(Self.choose(Self.audio(fallbacks: Array(all.prefix(2))), 3, Self.downloadsFirst, cloud: true)
            == .download("otherVoiceSameSpeed"))
        #expect(Self.choose(Self.audio(fallbacks: [all[0]]), 3, Self.downloadsFirst, cloud: true) == .download("otherVoiceOtherSpeed"))
        // An exact-match download (the current voice and speed) ranks first of all under
        // Downloads first.
        let mine = Self.download("mine", Self.current, [0..<10], madeAt: 0)
        #expect(Self.choose(Self.audio(fallbacks: all + [mine]), 3, Self.downloadsFirst, cloud: true) == .download("mine"))
        // Ranked against an explicit voice when the list has none.
        let none = Self.audio(voices: [], fallbacks: all, localOnly: [0..<24])
        let placement = none.downloadPlacement(forSentence: 3, preferredVoice: Self.otherVoiceOtherSpeed)
        #expect(placement.map { Self.name(none.fallbacks[$0.fallbackIndex]) } == "otherVoiceOtherSpeed")
        #expect(none.downloadPlacement(forSentence: 2, preferredVoice: nil) == nil)
        #expect(none.downloadPlacement(forSentence: 30, preferredVoice: nil) == nil)
        // The same within the buffer, which a download never stands in for.
        let buffers = [
            Self.buffer(Self.otherVoiceOtherSpeed, [0..<10], madeAt: 50), Self.buffer(Self.sameVoiceOtherSpeed, [0..<10], madeAt: 1),
        ]
        let mixed = Self.audio(fallbacks: buffers + all)
        #expect(Self.choose(mixed, 3, Self.bufferFirst, cloud: true) == .buffer("buffer:zh-CN-XiaoxiaoNeural 1.20"))
        #expect(mixed.fallbackPlacement(forSentence: 3, preferredVoice: Self.current, source: .current) == nil)
    }

    // MARK: The on-device voice

    @Test func theOnDeviceVoiceChosenIsCurrent() {
        let audio = Self.audio(voices: [], fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])], localOnly: [0..<24])
        #expect(Self.choose(audio, 3, Self.defaultOrder, cloud: true, onDevice: true) == .localOnly)
        #expect(Self.choose(audio, 3, Self.defaultOrder, cloud: false, onDevice: true) == .localOnly)
        #expect(Self.choose(audio, 3, Self.downloadsFirst, cloud: true, onDevice: true) == .download("d"))
        #expect(Self.choose(audio, 12, Self.downloadsFirst, cloud: true, onDevice: true) == .localOnly)
        #expect(Self.choose(audio, 2, Self.downloadsFirst, cloud: true, onDevice: true) == .skipped)
        // No usable config is not the same: the cloud can't play, so the download plays.
        #expect(Self.choose(audio, 3, Self.defaultOrder, cloud: false) == .download("d"))
    }

    @Test func outOfRange() {
        let audio = Self.audio(fallbacks: [])
        #expect(Self.choose(audio, -1, Self.defaultOrder, cloud: true) == .missing(afterGrace: nil))
        #expect(Self.choose(audio, 24, Self.downloadsFirst, cloud: false) == .missing(afterGrace: nil))
    }

    // MARK: No re-wait (design-3 §7.3 rule 5)

    /// Plays the sentences a fallback covers with `cloudCanPlay` flipping as `cloud` says,
    /// and returns how many grace waits happened. A wait ends with the grace (nothing
    /// current arrives), and its `afterGrace` plays.
    static func waits(
        _ audio: ChapterAudio, sentences: Range<Int>, cloud: (Int) -> Bool, previous start: PlayedSource? = nil,
        order: PlayFirstOrder = .default
    ) -> (waits: Int, played: [PlayedSource]) {
        var previous = start
        var waits = 0
        var played: [PlayedSource] = []
        for index in sentences {
            var source = audio.source(forSentence: index, order: order, cloudCanPlay: cloud(index), previous: previous)
            if case .missing(let after) = source {
                if source.startsGraceWait(after: previous) { waits += 1 }
                source = after.map(PlayFirstSource.fallback) ?? .localOnly
            }
            if let next = source.played {
                previous = next
                played.append(next)
            }
        }
        return (waits, played)
    }

    @Test func flappingOver20CoveredSentencesWaitsAtMostOnce() {
        let patterns: [(Int) -> Bool] = [{ $0 % 2 == 0 }, { $0 % 2 == 1 }, { ($0 / 2) % 2 == 0 }, { _ in true }]
        for (fallback, kind) in [
            (Self.download("d", Self.sameVoiceOtherSpeed, [0..<24]), PlayedSource.download),
            (Self.buffer(Self.sameVoiceOtherSpeed, [0..<24]), PlayedSource.buffer),
        ] {
            let audio = Self.audio(fallbacks: [fallback])
            for pattern in patterns {
                let run = Self.waits(audio, sentences: 3..<23, cloud: pattern)
                #expect(run.waits <= 1)
                #expect(run.played.allSatisfy { $0 == kind })
            }
            // After the on-device voice took over, a fallback takes over without waiting.
            let fromLocal = Self.waits(audio, sentences: 3..<23, cloud: { _ in true }, previous: .onDevice)
            #expect(fromLocal.waits == 0)
        }
    }

    @Test func whenTheDownloadEndsItWaitsOnceAgain() {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])])
        let run = Self.waits(audio, sentences: 3..<16, cloud: { _ in true })
        // One wait at the start, one where the download's range ends, then on-device.
        #expect(run.waits == 2)
        #expect(run.played.prefix(7).allSatisfy { $0 == .download })
        #expect(run.played.suffix(6).allSatisfy { $0 == .onDevice })
    }

    @Test func currentAudioTakesThePlaceBackAtACoveredSentence() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [8..<12])], fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<24])])
        #expect(Self.choose(audio, 7, Self.defaultOrder, cloud: true, previous: .download) == .download("d"))
        #expect(Self.choose(audio, 8, Self.defaultOrder, cloud: true, previous: .download) == .current)
        #expect(Self.choose(audio, 12, Self.defaultOrder, cloud: true, previous: .current) == .missing(afterGrace: "d"))
    }

    @Test func playedSources() throws {
        let audio = Self.audio(fallbacks: [
            Self.download("d", Self.sameVoiceOtherSpeed, [0..<10]), Self.buffer(Self.otherVoiceSameSpeed, [0..<10]),
        ])
        let placement = try #require(audio.downloadPlacement(forSentence: 3, preferredVoice: Self.current))
        #expect(placement.fallbackIndex == 0 && placement.source == .downloads)
        let buffered = try #require(audio.fallbackPlacement(forSentence: 3, preferredVoice: Self.current, source: .buffer))
        #expect(buffered.fallbackIndex == 1 && buffered.source == .buffer)
        #expect(PlayFirstSource.fallback(placement).played == .download)
        #expect(PlayFirstSource.fallback(buffered).played == .buffer)
        #expect(PlayFirstSource.localOnly.played == .onDevice)
        #expect(PlayFirstSource.skipped.played == nil)
        #expect(PlayFirstSource.missing(afterGrace: placement).played == nil)
        #expect(PlayFirstSource.missing(afterGrace: nil).startsGraceWait(after: nil))
        #expect(PlayFirstSource.missing(afterGrace: placement).startsGraceWait(after: .download))
        #expect(!PlayFirstSource.missing(afterGrace: nil).startsGraceWait(after: .onDevice))
        #expect(!PlayFirstSource.fallback(placement).startsGraceWait(after: nil))
        #expect(!PlayedSource.current.isLowerSource(in: .default))
        #expect(PlayedSource.download.isLowerSource(in: .default) && PlayedSource.onDevice.isLowerSource(in: .default))
        #expect(PlayedSource.buffer.isLowerSource(in: .default) && !PlayedSource.buffer.isLowerSource(in: Self.bufferFirst))
        #expect(Self.downloadsFirst.playsDownloadsFirst && !PlayFirstOrder.default.playsDownloadsFirst)
        #expect(audio.lowerPlacement(forSentence: 3, order: .default, preferredVoice: Self.current)?.source == .buffer)
    }
}

/// FINAL v4's "when the cloud cannot play (offline, out of quota, unreachable, rate-limited
/// past the wait)".
@Suite struct CloudPlayabilityTests {
    private func playability(
        path: CloudPlayability.Path = .usable, consent: Bool = true, usable: Bool = true, store: Bool = true,
        state: LinkState? = .healthy, failedCheck: Bool = false, retry: TimeInterval? = nil, buffered: TimeInterval = 0,
        configs: [LinkState] = []
    ) -> Bool {
        CloudPlayability(
            path: path, hasConsent: consent, hasUsableConfig: usable, storeAvailable: store, activeState: state,
            failedCheckInDegraded: failedCheck, rateLimitRetrySeconds: retry, bufferedSeconds: buffered,
            configStates: configs
        ).cloudCanPlay
    }

    @Test func canPlay() {
        #expect(playability(state: .healthy))
        #expect(playability(state: .recovering))
        #expect(playability(path: .unproven, state: nil))
        #expect(playability(path: .unproven, state: .degraded))
        #expect(playability(state: .rateLimited, retry: 20, buffered: 30))
        // One config out, another fine.
        #expect(playability(configs: [.quotaExhausted, .healthy]))
    }

    @Test func cannotPlay() {
        #expect(!playability(path: .offline))
        #expect(!playability(path: .satelliteOnly))
        #expect(!playability(path: .satelliteOnly, state: .healthy))
        #expect(!playability(path: .unproven, state: nil, failedCheck: true))
        #expect(!playability(state: .degraded, failedCheck: true))
        #expect(!playability(state: .offline))
        #expect(!playability(state: .serverTrouble))
        #expect(!playability(state: .rateLimited, retry: 40, buffered: 30))
        #expect(!playability(state: .rateLimited, retry: nil, buffered: 300))
        #expect(!playability(configs: [.quotaSuspected, .quotaExhausted, .authFailed, .configError]))
        #expect(!playability(configs: [.quotaExhausted, .unusable]))
        for state: LinkState in [.quotaSuspected, .quotaExhausted, .authFailed, .configError, .secretsUnavailable, .missingKey, .unusable] {
            #expect(!playability(state: state))
            #expect(CloudPlayability.isOut(state))
        }
        #expect(!playability(consent: false))
        #expect(!playability(usable: false))
        #expect(!playability(store: false))
    }

    @Test func fromTheLinkStatus() {
        let link = LinkStatus(
            activeConfigID: "a", state: .rateLimited,
            configs: [ConfigLinkStatus(configID: "a", state: .rateLimited, retryInSeconds: 12), ConfigLinkStatus(configID: "b", state: .healthy)],
            outlook: .expected)
        let short = CloudPlayability(link: link, path: .usable, hasConsent: true, failedCheckInDegraded: false, bufferedSeconds: 20)
        #expect(short.rateLimitRetrySeconds == 12)
        #expect(short.configStates == [.rateLimited, .healthy])
        #expect(short.cloudCanPlay)
        #expect(!CloudPlayability(link: link, path: .usable, hasConsent: true, failedCheckInDegraded: false, bufferedSeconds: 5).cloudCanPlay)
        #expect(!CloudPlayability(link: link, path: .satelliteOnly, hasConsent: true, failedCheckInDegraded: false, bufferedSeconds: 20).cloudCanPlay)

        let none = CloudPlayability(
            link: LinkStatus(outlook: .unavailable(.noUsableConfig)), path: .usable, hasConsent: true,
            failedCheckInDegraded: false, bufferedSeconds: 0)
        #expect(!none.hasUsableConfig && !none.cloudCanPlay)
        let full = CloudPlayability(
            link: LinkStatus(state: .healthy, outlook: .unavailable(.audioStoreUnavailable)), path: .usable, hasConsent: true,
            failedCheckInDegraded: false, bufferedSeconds: 0)
        #expect(!full.storeAvailable && !full.cloudCanPlay)
        let chosen = CloudPlayability(
            link: LinkStatus(state: .healthy, outlook: .unavailable(.onDeviceVoiceChosen)), path: .usable, hasConsent: true,
            failedCheckInDegraded: false, bufferedSeconds: 0)
        #expect(chosen.cloudCanPlay)
    }
}
