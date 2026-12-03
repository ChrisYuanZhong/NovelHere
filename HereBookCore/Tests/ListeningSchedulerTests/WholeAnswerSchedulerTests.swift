import AudioCodec
import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// Decision 81: whether an answer arrived whole is a fact of the connection, never a
// measurement of its sound. Through the real store and the real analysis of real Azure
// audio.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

/// The drives of 2026-12-02 in sentences written for the test (not from a book): a quoted line of 47
/// characters ending "——”" (drive 1, sentence #148) and one of 65 ending "。”" (drive 2,
/// sentence #201), with short sentences around them and the story after.
private enum DriveText {
    static let line47 = "“雨要是一直不停的话，我们就先在那个旧车站的候车室里等着，等最后一班夜车开过来再一起上去——”"
    static let line65 = "“你先把这些箱子都搬到楼上的储藏室里去，然后再去厨房看看水壶是不是还开着，最后记得把阳台和那两间卧室的窗户也都关好，再下来吃饭。”"
    static let shortA = "他们说完就各自去忙了。"
    static let shortB = "天黑以后，雨果然小了一些。"
    static let hmm = "“嗯。”"

    /// One chapter: `lines`, one paragraph each, then the story.
    static func chapter(_ lines: [String]) -> [ChapterContent] {
        [ChapterContent(title: "第1节", text: (lines + Fixture.paragraphs).joined(separator: "\n"))]
    }
}

extension Fixture {
    /// A whole Azure answer that ends in a breath (`breath_s4.mp3`): zh-CN-XiaoxiaoMultilingualNeural,
    /// audio-24khz-96kbitrate-mono-mp3, prosody rate 1.25, over HTTP/2 on 2026-12-02, speaking
    /// a 62-character quoted line written for the test (`breath_s4.txt`, not from a book). 368
    /// frames of 288 bytes, 8.832 s: the last syllable ends at 8.31 s, a breath (-42 to -45 dBFS)
    /// at 8.43-8.55 s, then 0.272 s of digital zeros. Decision 80 needed 0.32 s of closing
    /// silence at 1.25x and judged it cut, as it did the drives' two answers, which ended the
    /// same way.
    static let breathAnswer = try! Data(contentsOf: directory.appendingPathComponent("breath_s4.mp3"))
}

/// Bytes that have all arrived, for an analysis outside the scheduler.
private struct EndedBytes: PieceByteSource {
    let data: Data

    init(_ data: Data) {
        self.data = data
    }

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        guard offset < data.count else { return Data() }
        return data.subdata(in: offset..<min(offset + maxLength, data.count))
    }

    func progress() async -> PieceByteProgress {
        PieceByteProgress(availableBytes: data.count, hasEnded: true)
    }
}

/// A 200 whose transfer ended without an error, over HTTP/2: the owner's answers were such.
private func wholeBody(_ audio: Data) -> [SynthesisEvent] {
    [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))]
        + stride(from: 0, to: audio.count, by: 20_000).map { .bytes(audio.subdata(in: $0..<min($0 + 20_000, audio.count))) }
        + [.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: audio.count),
            bodyFraming: .streamFrames, networkProtocol: .h2, timing: Responses.timing(0, 0.5)))]
}

/// A cold start at 1x at sentence 0 with this first request size.
private func coldStart(_ harness: SchedulerHarness, firstRequestSize: Int) async {
    await harness.start([Configs.withFirstRequestSize(firstRequestSize, Configs.a)])
    await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
    await harness.advance(by: 0.6)
}

/// Every sentence of `range` plays from stored cloud audio, and none is left to the
/// on-device voice.
private func expectPlayedInTheCloudVoice(
    _ harness: SchedulerHarness, _ range: Range<Int>, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero), sourceLocation: sourceLocation)
    #expect(audio.localOnly.isEmpty, sourceLocation: sourceLocation)
    for sentence in range {
        guard case .stored = audio.source(forSentence: sentence) else {
            Issue.record("sentence \(sentence) has no stored cloud audio", sourceLocation: sourceLocation)
            return
        }
    }
}

@Suite struct WholeAnswerTests {
    /// The breath fixture is what the drives' answers were: valid audio whose closing
    /// silence is under what decision 80 asked for at 1.25x.
    @Test func theBreathAnswerIsValidAudioThatDecision80TookForCut() async throws {
        let analysis = try await PieceAnalyzer(
            bytes: EndedBytes(Fixture.breathAnswer), sentences: [AlignmentSentence(ttsText: DriveText.line47)],
            speed: 1.25).analyze()
        #expect(analysis.check == .valid)
        #expect(analysis.frames.frameCount == 368)
        #expect(abs(analysis.duration - 8.832) < 1e-9)
        #expect(analysis.trailingSilence < 0.4 / 1.25)
    }

    /// Drive 1, replayed: a piece of the 47-character line alone, answered whole over HTTP/2
    /// by audio that ends in a breath. Build 14 judged it cut, bought it again and again
    /// and gave it to the on-device voice. Now it is stored whole and played in the cloud
    /// voice; it is bought once, the link stays `healthy`, nothing is booked as lost, and
    /// the log line says what arrived.
    @Test func driveOneTheFortySevenCharacterLineIsBoughtOnceAndPlayedInTheCloudVoice() async throws {
        let harness = try SchedulerHarness(chapters: DriveText.chapter([DriveText.line47, DriveText.line65, DriveText.shortA]))
        defer { harness.removeFiles() }
        await coldStart(harness, firstRequestSize: 80)
        try #require(await harness.piece(of: 0)?.range == 0..<1)
        #expect(harness.requests[0].request.text == DriveText.line47)
        await harness.answer(0, with: wholeBody(Fixture.breathAnswer))

        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .complete)
        #expect(settled.receivedCounted == settled.reservedCounted && settled.lostCounted == 0)
        #expect(settled.audio == ReceivedAudioDiagnostic(
            transferEnd: .clean, check: .valid, frames: 368, audioSeconds: 8.832, strayBytes: 0))
        #expect(settled.bodyFraming == .streamFrames)
        try await expectPlayedInTheCloudVoice(harness, 0..<1)
        #expect(await harness.link().configs.first?.state == .healthy)

        // A minute of listening: the line is never asked for again, nothing goes to the
        // on-device voice, and the cloud voice goes on after it.
        let sim = ListeningSimulation(harness: harness)
        await sim.run(for: 60)
        #expect(harness.requests.count { $0.request.text.contains(DriveText.line47) } == 1)
        #expect(sim.localVoiceSeconds == 0)
        #expect(sim.sent.contains { $0.range?.lowerBound == 1 })
        #expect(harness.requestDiagnostics().allSatisfy { $0.outcome == .complete && $0.lostCounted == 0 })
        #expect(await harness.link().configs.first?.state == .healthy)
    }

    /// Drive 2, replayed: a piece of four sentences that ends with the 65-character line,
    /// answered whole by audio with a breath inside it and one at its end (the breath
    /// fixture twice). Build 14 kept only the sentences before the breath and bought the
    /// rest again. Now every sentence is stored and played in the cloud voice, once.
    @Test func driveTwoTheSixtyFiveCharacterLineIsBoughtOnceAndPlayedInTheCloudVoice() async throws {
        let harness = try SchedulerHarness(chapters: DriveText.chapter(
            [DriveText.shortA, DriveText.shortB, DriveText.line47, DriveText.line65]))
        defer { harness.removeFiles() }
        await coldStart(harness, firstRequestSize: 140)
        try #require(await harness.piece(of: 0)?.range == 0..<4)
        #expect(harness.requests[0].request.text.hasSuffix(DriveText.line65))
        await harness.answer(0, with: wholeBody(Fixture.breathAnswer + Fixture.breathAnswer))

        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .complete)
        #expect(settled.lostCounted == 0)
        #expect(settled.audio?.frames == 736)
        try await expectPlayedInTheCloudVoice(harness, 0..<4)

        let sim = ListeningSimulation(harness: harness)
        await sim.run(for: 60)
        #expect(harness.requests.count { $0.request.text.contains(DriveText.line65) } == 1)
        #expect(sim.localVoiceSeconds == 0)
        #expect(harness.requestDiagnostics().allSatisfy { $0.outcome == .complete && $0.lostCounted == 0 })
        #expect(await harness.link().configs.first?.state == .healthy)
    }

    /// "Whatever its audio sounds like": an answer whose transfer ended clean is whole even
    /// when its audio stops in the middle of a word. The transport is the judge; the
    /// aligner only places the highlight. Both sentences are stored and nothing is bought
    /// again.
    @Test func aCleanEndIsWholeEvenWhenItsAudioStopsInSpeech() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStart(harness, firstRequestSize: 80)
        try #require(await harness.piece(of: 0)?.range == 0..<2)
        // 14 s of the 16.2 s answer, on a frame boundary: inside the second sentence.
        await harness.answer(0, with: wholeBody(Fixture.audio.prefix(583 * 144)))
        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .complete)
        #expect(settled.audio?.check == .valid)
        try await expectPlayedInTheCloudVoice(harness, 0..<2)
        await harness.listen(.playing, at: 0, stayed: 5, played: 7)
        await harness.advance(by: 5)
        #expect(harness.requests.dropFirst().allSatisfy { ($0.request.text.contains(Fixture.audioText)) == false })
    }

    /// "嗯。" must play: a piece that opens with a one-character line, answered with under
    /// half a second of audio (20 frames, 0.48 s). Decision 80 and the builds before it
    /// refused any answer under 0.5 s as a loss and gave its sentences to the on-device
    /// voice for good; now it is stored and the line plays in the cloud voice.
    @Test func aOneCharacterLinePlaysInTheCloudVoice() async throws {
        let harness = try SchedulerHarness(chapters: DriveText.chapter([DriveText.hmm, DriveText.shortA]))
        defer { harness.removeFiles() }
        await coldStart(harness, firstRequestSize: 50)
        let piece = try #require(await harness.piece(of: 0))
        try #require(piece.range.lowerBound == 0)
        #expect(harness.requests[0].request.text.hasPrefix(DriveText.hmm))
        await harness.answer(0, with: wholeBody(Fixture.audio.prefix(20 * 144)))
        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .complete)
        #expect(settled.audio?.audioMilliseconds == 480)
        try await expectPlayedInTheCloudVoice(harness, piece.range)
    }
}

@Suite struct InvalidAnswerTests {
    /// Decision 81: an answer whose transfer ended clean and whose body is not audio (here
    /// empty) is the provider's error, handled as an answer the service does not document:
    /// asked once more, then handed on. It is no link loss; nothing of it is kept. The
    /// hand-on is for this process only: the provider's trouble may pass, so nothing is
    /// written to the store, and a later launch asks the voice again.
    @Test(arguments: [InvalidBody.empty, .cutFrame, .notMP3])
    func aBodyThatIsNotAudioIsAPieceErrorAndHandedOnAfterTheSecond(_ body: InvalidBody) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        // A config that has worked: an undocumented answer is a piece error there.
        var config = Configs.withFirstRequestSize(80, Configs.a)
        config.hasSucceededBefore = true
        await harness.start([config])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(await harness.piece(of: 0)?.range == 0..<2)
        await harness.answer(0, with: wholeBody(body.bytes))
        let first = try #require(harness.requestDiagnostics().first)
        #expect(first.outcome == .invalidAudio)
        #expect(first.audio?.check == body.check)
        #expect(first.audio?.transferEnd == .clean)
        #expect(await harness.link().configs.first?.state == .healthy)
        // The retry is a piece after the seek's first one: the debouncer paces it (~4.3 s).
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        #expect(harness.requests[1].request.text == harness.requests[0].request.text)
        await harness.answer(1, with: wholeBody(body.bytes))
        await harness.advance(by: 4)
        let sentences = try await harness.sentences()
        let stored = try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: 0, fingerprints: [Configs.azureA.fingerprint], sentences: sentences)
        #expect(stored[Configs.azureA.fingerprint]?.excluded.isEmpty != false)
        #expect(stored[Configs.azureA.fingerprint]?.coverage.isCovered(0) != true)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.localOnly == [0..<2])
        #expect(harness.requests.dropFirst(2).allSatisfy { $0.request.text != harness.requests[0].request.text })
        #expect(await harness.link().configs.first?.state == .healthy)
    }
}

/// Bodies that are not audio, each with the check that says so.
enum InvalidBody: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case empty, cutFrame, notMP3

    var testDescription: String { rawValue }

    var bytes: Data {
        switch self {
        case .empty: Data()
        // The whole answer but for the last 100 bytes: its last frame is cut off.
        case .cutFrame: Fixture.audio.dropLast(100)
        case .notMP3: Data(String(repeating: "not audio ", count: 2_000).utf8)
        }
    }

    var check: ReceivedAudioCheck {
        switch self {
        case .empty, .notMP3: .noFrames
        case .cutFrame: .strayBytes
        }
    }
}

@Suite struct SpentLinkMemoryRelaunchTests {
    /// Build 13 launched `degraded` from the memory the 10:02 loss had saved 7 hours before
    /// (level 0, a ceiling of 498 for 10 minutes). Through the real store and launch: a
    /// spent memory starts nothing; one with something left still starts `degraded`.
    @Test(arguments: [(level: 0, ceiling: 498 as Int?, savedSecondsAgo: 7.0 * 3600, degraded: false),
                      (level: 2, ceiling: nil, savedSecondsAgo: 7.0 * 3600, degraded: true),
                      (level: 0, ceiling: 498, savedSecondsAgo: 120, degraded: true)])
    func aRelaunchStartsDegradedOnlyFromWhatIsLeft(level: Int, ceiling: Int?, savedSecondsAgo: TimeInterval, degraded: Bool) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let host = try #require(Configs.azureA.host as String?)
        try harness.database.linkMemory.saveLinkMemory(SavedLinkMemory(
            savedAt: harness.dates.now().addingTimeInterval(-savedSecondsAgo),
            links: [LinkMemory(host: host, lossLevel: level, ceiling: ceiling, ceilingSecondsLeft: ceiling == nil ? 0 : 600)]))
        await harness.start([Configs.withFirstRequestSize(80, Configs.a)])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        #expect(await harness.link().configs.first?.state == (degraded ? .degraded : .healthy))
    }
}
