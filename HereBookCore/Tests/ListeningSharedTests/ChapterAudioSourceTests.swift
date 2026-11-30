import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningShared

/// Play First (owner, FINAL v4; C2, C5, C6): `ChapterAudio.source(forSentence:playFirst:
/// cloudCanPlay:previous:)` and the `cloudCanPlay` mapping.
@Suite struct ChapterAudioSourceTests {
    static let current = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3", serverRate: "1.50")
    static let sameVoiceOtherSpeed = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3", serverRate: "1.20")
    static let otherVoiceSameSpeed = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3", serverRate: "1.50")
    static let otherVoiceOtherSpeed = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3")
    static let chapter = ChapterKey(bookID: "b", chapterIndex: 0)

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

    static func voice(_ voice: VoiceFingerprint, _ ranges: [Range<Int>]) -> VoiceCoverage {
        VoiceCoverage(configID: voice.voice, fingerprint: voice, coverage: coverage(voice, ranges))
    }

    static func download(
        _ id: String, _ voice: VoiceFingerprint, _ ranges: [Range<Int>], madeAt: TimeInterval = 0
    ) -> SourcedCoverage {
        SourcedCoverage(
            origin: .download(DownloadID(rawValue: id)), configID: voice.voice, fingerprint: voice, voiceName: voice.voice,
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
        case current, download(String), skipped, localOnly, missing(afterGrace: String?)
    }

    static func kind(_ source: PlayFirstSource, in audio: ChapterAudio) -> Kind {
        switch source {
        case .current: .current
        case .download(let placement): .download(audio.fallbacks[placement.fallbackIndex].downloadID.rawValue)
        case .skipped: .skipped
        case .localOnly: .localOnly
        case .missing(let after): .missing(afterGrace: after.map { audio.fallbacks[$0.fallbackIndex].downloadID.rawValue })
        }
    }

    static func choose(
        _ audio: ChapterAudio, _ index: Int, _ playFirst: PlayFirst, cloud: Bool, previous: PlayedSource? = nil,
        onDevice: Bool = false
    ) -> Kind {
        kind(audio.source(
            forSentence: index, playFirst: playFirst, cloudCanPlay: cloud, previous: previous, onDeviceVoiceChosen: onDevice),
             in: audio)
    }

    // MARK: Current

    @Test func currentPlaysCurrentAudioFirstWhateverIsDownloaded() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<4])], fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])])
        #expect(Self.choose(audio, 1, .current, cloud: true) == .current)
        #expect(Self.choose(audio, 1, .current, cloud: false) == .current)
        #expect(Self.choose(audio, 2, .current, cloud: true) == .skipped)
    }

    @Test func currentWaitsWhileTheCloudCanPlayThenTheDownloadAfterTheGrace() {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])])
        // Fresh start, or after current audio: wait for the cloud; the download after the grace.
        #expect(Self.choose(audio, 5, .current, cloud: true) == .missing(afterGrace: "d"))
        #expect(Self.choose(audio, 5, .current, cloud: true, previous: .current) == .missing(afterGrace: "d"))
        // Nothing covers: wait as today, the on-device voice after the grace.
        #expect(Self.choose(audio, 12, .current, cloud: true) == .missing(afterGrace: nil))
    }

    @Test func currentUsesTheDownloadAtOnceWhenTheCloudCantPlay() {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])])
        #expect(Self.choose(audio, 5, .current, cloud: false) == .download("d"))
        #expect(Self.choose(audio, 5, .current, cloud: false, previous: .current) == .download("d"))
        // Nothing covers: as today.
        #expect(Self.choose(audio, 12, .current, cloud: false) == .missing(afterGrace: nil))
    }

    @Test func excludedSentencesTakeADownloadWithoutWaiting() {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])], localOnly: [5..<7, 15..<16])
        #expect(Self.choose(audio, 5, .current, cloud: true) == .download("d"))
        #expect(Self.choose(audio, 15, .current, cloud: true) == .localOnly)
    }

    /// The failover parts of a download play as current audio while their voice is in the
    /// list at the current speed.
    @Test func failoverPartsCountAsCurrent() {
        // The download started with Xiaoxiao 1.5x and moved to Yunxi 1.5x at sentence 6.
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<6]), Self.voice(Self.otherVoiceSameSpeed, [6..<12])],
            fallbacks: [
                Self.download("d", Self.current, [0..<6]), Self.download("d", Self.otherVoiceSameSpeed, [6..<12]),
            ])
        for index in [0, 5, 6, 11] {
            #expect(Self.choose(audio, index, .current, cloud: true) == .current)
            #expect(Self.choose(audio, index, .current, cloud: false) == .current)
        }
        // Under Downloads the same audio plays, as the download's.
        #expect(Self.choose(audio, 6, .downloads, cloud: true) == .download("d"))
    }

    // MARK: Downloads

    @Test func downloadsPlaysACoveringDownloadFirstEvenOnline() {
        let audio = Self.audio(
            voices: [Self.voice(Self.current, [0..<4])], fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [2..<10])])
        #expect(Self.choose(audio, 3, .downloads, cloud: true) == .download("d"))
        #expect(Self.choose(audio, 3, .downloads, cloud: false) == .download("d"))
        // Before the download: current audio; past it: Current with its grace; then on-device.
        #expect(Self.choose(audio, 1, .downloads, cloud: true) == .current)
        #expect(Self.choose(audio, 12, .downloads, cloud: true) == .missing(afterGrace: nil))
        #expect(Self.choose(audio, 12, .downloads, cloud: false) == .missing(afterGrace: nil))
    }

    @Test func theOrderWithinDownloads() {
        // Same voice first, then same speed, then newest.
        let all = [
            Self.download("otherVoiceOtherSpeed", Self.otherVoiceOtherSpeed, [0..<10], madeAt: 50),
            Self.download("otherVoiceSameSpeed", Self.otherVoiceSameSpeed, [0..<10], madeAt: 40),
            Self.download("sameVoiceOld", Self.sameVoiceOtherSpeed, [0..<10], madeAt: 10),
            Self.download("sameVoiceNew", Self.sameVoiceOtherSpeed, [0..<10], madeAt: 20),
        ]
        #expect(Self.choose(Self.audio(fallbacks: all), 3, .downloads, cloud: true) == .download("sameVoiceNew"))
        #expect(Self.choose(Self.audio(fallbacks: Array(all.prefix(2))), 3, .downloads, cloud: true)
            == .download("otherVoiceSameSpeed"))
        #expect(Self.choose(Self.audio(fallbacks: [all[0]]), 3, .downloads, cloud: true) == .download("otherVoiceOtherSpeed"))
        // A download of the current voice and speed ranks first of all.
        let mine = Self.download("mine", Self.current, [0..<10], madeAt: 0)
        #expect(Self.choose(Self.audio(fallbacks: all + [mine]), 3, .downloads, cloud: true) == .download("mine"))
        // Ranked against an explicit voice when the list has none.
        let none = Self.audio(voices: [], fallbacks: all, localOnly: [0..<24])
        let placement = none.downloadPlacement(forSentence: 3, preferredVoice: Self.otherVoiceOtherSpeed)
        #expect(placement.map { none.fallbacks[$0.fallbackIndex].downloadID.rawValue } == "otherVoiceOtherSpeed")
        #expect(none.downloadPlacement(forSentence: 2, preferredVoice: nil) == nil)
        #expect(none.downloadPlacement(forSentence: 30, preferredVoice: nil) == nil)
    }

    // MARK: The on-device voice

    @Test func theOnDeviceVoiceChosenIsCurrent() {
        let audio = Self.audio(voices: [], fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])], localOnly: [0..<24])
        #expect(Self.choose(audio, 3, .current, cloud: true, onDevice: true) == .localOnly)
        #expect(Self.choose(audio, 3, .current, cloud: false, onDevice: true) == .localOnly)
        #expect(Self.choose(audio, 3, .downloads, cloud: true, onDevice: true) == .download("d"))
        #expect(Self.choose(audio, 12, .downloads, cloud: true, onDevice: true) == .localOnly)
        #expect(Self.choose(audio, 2, .downloads, cloud: true, onDevice: true) == .skipped)
        // No usable config is not the same: the cloud can't play, so the download plays.
        #expect(Self.choose(audio, 3, .current, cloud: false) == .download("d"))
    }

    @Test func outOfRange() {
        let audio = Self.audio(fallbacks: [])
        #expect(Self.choose(audio, -1, .current, cloud: true) == .missing(afterGrace: nil))
        #expect(Self.choose(audio, 24, .downloads, cloud: false) == .missing(afterGrace: nil))
    }

    // MARK: No re-wait (design-3 §7.3 rule 5)

    /// Plays 20 sentences a download covers with `cloudCanPlay` flipping as `cloud` says,
    /// and returns how many grace waits happened. A wait ends with the grace (nothing
    /// current arrives), and its `afterGrace` plays.
    static func waits(
        _ audio: ChapterAudio, sentences: Range<Int>, cloud: (Int) -> Bool, previous start: PlayedSource? = nil
    ) -> (waits: Int, played: [PlayedSource]) {
        var previous = start
        var waits = 0
        var played: [PlayedSource] = []
        for index in sentences {
            var source = audio.source(forSentence: index, playFirst: .current, cloudCanPlay: cloud(index), previous: previous)
            if case .missing(let after) = source {
                if source.startsGraceWait(after: previous) { waits += 1 }
                source = after.map(PlayFirstSource.download) ?? .localOnly
            }
            if let next = source.played {
                previous = next
                played.append(next)
            }
        }
        return (waits, played)
    }

    @Test func flappingOver20CoveredSentencesWaitsAtMostOnce() {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<24])])
        for pattern in [{ (i: Int) in i % 2 == 0 }, { i in i % 2 == 1 }, { i in (i / 2) % 2 == 0 }, { _ in true }] {
            let run = Self.waits(audio, sentences: 3..<23, cloud: pattern)
            #expect(run.waits <= 1)
            #expect(run.played.allSatisfy { $0 == .download })
        }
        // After the on-device voice took over, a download takes over without waiting.
        let fromLocal = Self.waits(audio, sentences: 3..<23, cloud: { _ in true }, previous: .onDevice)
        #expect(fromLocal.waits == 0)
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
        #expect(Self.choose(audio, 7, .current, cloud: true, previous: .download) == .download("d"))
        #expect(Self.choose(audio, 8, .current, cloud: true, previous: .download) == .current)
        #expect(Self.choose(audio, 12, .current, cloud: true, previous: .current) == .missing(afterGrace: "d"))
    }

    @Test func playedSources() throws {
        let audio = Self.audio(fallbacks: [Self.download("d", Self.sameVoiceOtherSpeed, [0..<10])])
        let placement = try #require(audio.downloadPlacement(forSentence: 3, preferredVoice: Self.current))
        #expect(placement.fallbackIndex == 0)
        #expect(PlayFirstSource.download(placement).played == .download)
        #expect(PlayFirstSource.localOnly.played == .onDevice)
        #expect(PlayFirstSource.skipped.played == nil)
        #expect(PlayFirstSource.missing(afterGrace: placement).played == nil)
        #expect(PlayFirstSource.missing(afterGrace: nil).startsGraceWait(after: nil))
        #expect(PlayFirstSource.missing(afterGrace: placement).startsGraceWait(after: .download))
        #expect(!PlayFirstSource.missing(afterGrace: nil).startsGraceWait(after: .onDevice))
        #expect(!PlayFirstSource.download(placement).startsGraceWait(after: nil))
        #expect(!PlayedSource.current.isLowerSource)
        #expect(PlayedSource.download.isLowerSource && PlayedSource.onDevice.isLowerSource)
        #expect(PlayFirst.downloads.playsDownloadsFirst && !PlayFirst.current.playsDownloadsFirst)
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
