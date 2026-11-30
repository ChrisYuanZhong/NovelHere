import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningShared

@Suite struct ChapterAudioTests {
    static let primary = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-A", outputFormat: "mp3")
    static let secondary = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-B", outputFormat: "mp3")
    static let chapter = ChapterKey(bookID: "b", chapterIndex: 0)

    /// Six sentences of ten characters; sentence 2 has nothing to say.
    static let sentences: [TTSSentence] = (0..<6).map { index in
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

    static func coverage(_ voice: VoiceFingerprint, pieces: [StoredPiece]) -> VoiceCoverage {
        VoiceCoverage(
            configID: voice.voice, fingerprint: voice,
            coverage: CoverageMap(chapterIndex: 0, fingerprint: voice, sentences: sentences, pieces: pieces))
    }

    struct NoBytes: PieceByteSource {
        func read(at offset: Int, maxLength: Int) async throws -> Data { Data() }
        func progress() async -> PieceByteProgress { PieceByteProgress(availableBytes: 0, hasEnded: true) }
    }

    static func arriving(_ range: Range<Int>, voice: VoiceFingerprint) -> ArrivingPiece {
        ArrivingPiece(
            pieceID: UUID(), configID: voice.voice, fingerprint: voice, sentenceRange: range,
            spokenSentences: range.filter { !sentences[$0].isSkipped }, bytes: NoBytes())
    }

    @Test func voicesAreTriedInOrderEachWithItsStoredAudioThenItsArrivingResponse() {
        let audio = ChapterAudio(
            chapter: Self.chapter, sentences: Self.sentences,
            voices: [
                Self.coverage(Self.primary, pieces: [Self.piece(0..<2, voice: Self.primary)]),
                Self.coverage(Self.secondary, pieces: [Self.piece(0..<5, voice: Self.secondary)]),
            ],
            arriving: [Self.arriving(3..<4, voice: Self.primary), Self.arriving(5..<6, voice: Self.secondary)],
            localOnly: [], revision: 1)

        guard case .stored(let voice, let location) = audio.source(forSentence: 1) else {
            Issue.record("sentence 1 should be stored audio of the primary voice")
            return
        }
        #expect(voice == 0)
        #expect(location.entryIndex == 1)
        // The primary voice's arriving response wins over the secondary's stored audio.
        guard case .arriving(let arriving, let entry) = audio.source(forSentence: 3) else {
            Issue.record("sentence 3 should come from the primary voice's arriving response")
            return
        }
        #expect(arriving == 0)
        #expect(entry == 0)
        // Where the primary voice has nothing, the secondary's stored audio plays.
        guard case .stored(let fallback, _) = audio.source(forSentence: 4) else {
            Issue.record("sentence 4 should be stored audio of the secondary voice")
            return
        }
        #expect(fallback == 1)
        guard case .arriving(1, 0) = audio.source(forSentence: 5) else {
            Issue.record("sentence 5 should come from the secondary voice's arriving response")
            return
        }
    }

    @Test func skippedLocalOnlyAndMissingSentences() {
        let audio = ChapterAudio(
            chapter: Self.chapter, sentences: Self.sentences,
            voices: [Self.coverage(Self.primary, pieces: [])], arriving: [], localOnly: [3..<5], revision: 1)
        guard case .skipped = audio.source(forSentence: 2) else {
            Issue.record("a sentence with nothing to say is skipped")
            return
        }
        guard case .localOnly = audio.source(forSentence: 4) else {
            Issue.record("an excluded range is spoken by the on-device voice")
            return
        }
        guard case .missing = audio.source(forSentence: 5), case .missing = audio.source(forSentence: 6),
              case .missing = audio.source(forSentence: -1) else {
            Issue.record("uncovered and out-of-range sentences are missing")
            return
        }
    }

    @Test func fallbacksDefaultToNoneAndNeverChangeTheCurrentChoice() {
        let plain = ChapterAudio(
            chapter: Self.chapter, sentences: Self.sentences, voices: [Self.coverage(Self.primary, pieces: [])],
            arriving: [], localOnly: [], revision: 1)
        #expect(plain.fallbacks.isEmpty)
        let download = SourcedCoverage(
            origin: .download(DownloadID(rawValue: "d")), configID: "gone", fingerprint: Self.secondary, voiceName: "B",
            speed: 1.2, madeAt: Date(timeIntervalSince1970: 0),
            coverage: CoverageMap(
                chapterIndex: 0, fingerprint: Self.secondary, sentences: Self.sentences,
                pieces: [Self.piece(0..<6, voice: Self.secondary)]))
        #expect(download.downloadID == DownloadID(rawValue: "d"))
        let withDownload = ChapterAudio(
            chapter: Self.chapter, sentences: Self.sentences, voices: [Self.coverage(Self.primary, pieces: [])],
            arriving: [], localOnly: [], revision: 1, fallbacks: [download])
        // `source(forSentence:)` is the Current half only: a download is not current audio.
        guard case .missing = withDownload.source(forSentence: 1) else {
            Issue.record("download coverage is not current coverage")
            return
        }
    }

    @Test func withoutCloudVoicesASkippedSentenceIsStillSkipped() {
        let audio = ChapterAudio(
            chapter: Self.chapter, sentences: Self.sentences, voices: [], arriving: [], localOnly: [0..<6], revision: 1)
        guard case .skipped = audio.source(forSentence: 2), case .localOnly = audio.source(forSentence: 0) else {
            Issue.record("the on-device voice speaks what is spoken, and nothing else")
            return
        }
    }
}

@Suite struct LinkAndDemandTests {
    @Test func everyCloudStateHasItsLinkState() {
        let states: [CloudState] = [
            .healthy, .offline, .degraded, .recovering, .serverTrouble, .rateLimited(until: 5, consecutive: 2),
            .quotaSuspected, .quotaExhausted, .authFailed, .configError,
        ]
        #expect(states.map(LinkState.init).map(\.rawValue) == [
            "healthy", "offline", "degraded", "recovering", "serverTrouble", "rateLimited",
            "quotaSuspected", "quotaExhausted", "authFailed", "configError",
        ])
    }

    @Test func networkTroubleDoesNotBelongToTheConfig() {
        let network: Set<LinkState> = [.healthy, .offline, .degraded, .recovering, .serverTrouble]
        for state in LinkState.allCases {
            #expect(state.belongsToConfig == !network.contains(state))
        }
    }

    @Test func activitiesSayWhatAudioIsWanted() {
        let local = LocalVoicePlayhead(
            sentence: SentencePosition(chapterIndex: 1, sentenceIndex: 4), remainingSeconds: -1, secondsPerCharacter: 0.2)
        #expect(local.remainingSeconds == 0)
        #expect(local.handoffPlayhead == HandoffPlanner.LocalPlayhead(sentence: 4, remainingSeconds: 0, secondsPerCharacter: 0.2))
        let activities: [ListeningActivity] = [.idle, .paused, .playing, .waitingForNetwork(since: 3), .localVoice(local)]
        #expect(activities.map(\.isAudible) == [false, false, true, false, true])
        #expect(activities.map(\.isWaitingForNetwork) == [false, false, false, true, false])
        #expect(activities.map(\.wantsAudio) == [false, false, true, true, true])
        #expect(activities.map { $0.localVoice != nil } == [false, false, false, false, true])
    }

    @Test func aDemandHasNoNegativeTimes() {
        let demand = ListeningDemand(
            bookID: "b", playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0), playedSecondsInSentence: -1,
            activity: .playing, stayedSeconds: -4)
        #expect(demand.playedSecondsInSentence == 0)
        #expect(demand.stayedSeconds == 0)
        #expect(ListeningDemand.idle.bookID == nil)
        #expect(ListeningDemand.idle.activity == .idle)
    }

    @Test func sentencePositionsAreOrderedByChapterThenSentence() {
        let positions = [
            SentencePosition(chapterIndex: 2, sentenceIndex: 0), SentencePosition(chapterIndex: 1, sentenceIndex: 9),
            SentencePosition(chapterIndex: 1, sentenceIndex: 3),
        ]
        #expect(positions.sorted().map(\.sentenceIndex) == [3, 9, 0])
    }
}
