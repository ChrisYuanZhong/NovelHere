import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import ListeningTestSupport
import Playback
import Synchronization
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Review probe: the coordinator over Playback's real renderer in offline rendering mode,
/// playing a chapter made of real Azure answers (the A_80 fixture, Lu Xun, public domain),
/// each copy one stored piece with the aligner's real timing. The rendered output is
/// measured at every join (M2: "≤ 1 audible seam per 50 joins") and the highlight is
/// compared with the speech onsets it should follow.
@MainActor @Suite(.serialized) struct ReviewJoinSeamTests {
    static let voice = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3-24k")
    static let bookID = "seam-book"

    /// What one rendered run measured.
    struct Run {
        var output: [Float]
        /// Output seconds at which the renderer's position entered each item after the first.
        var joins: [TimeInterval]
        /// Output seconds at which the highlight changed, and to what.
        var highlightChanges: [(time: TimeInterval, sentence: Int)]
    }

    /// Copies of the answer in one chapter; `paragraphBreaks` says after which copies a new
    /// paragraph begins. `speed` is the listening speed, which is synthesized: the renderer
    /// plays the stored audio at 1x at every speed.
    static func render(copies: Int, paragraphBreaks: Set<Int>, speed: Double) async throws -> Run {
        let text = AzureAudio.text
        var chapterText = ""
        var copyStarts: [Int] = []
        for copy in 0..<copies {
            copyStarts.append(chapterText.utf16.count)
            chapterText += text
            if copy < copies - 1, paragraphBreaks.contains(copy) { chapterText += "\n" }
        }
        let book = InMemoryBookText()
        book.add(
            bookID: bookID, metadata: BookMetadata(title: "Seams", author: nil, language: "zh-CN"),
            chapters: [ChapterContent(title: "Seams", text: chapterText)])
        let chapter = try await book.chapter(bookID: bookID, index: 0)
        let sentences = chapter.sentences(speakingTitle: true)
        let length = text.utf16.count

        // One analysis of the answer serves every copy.
        let firstCopy = sentences.indices.filter { sentences[$0].sentence.range.upperBound <= length }
        let alignment = firstCopy.map { AlignmentSentence(ttsText: sentences[$0].ttsText) }
        let analyzed = try await PieceAnalyzer(bytes: SeamBytes(data: AzureAudio.mp3), sentences: alignment).analyze()
        let timing = analyzed.wholeTiming()

        var records: [UUID: PieceRecord] = [:]
        var pieces: [StoredPiece] = []
        for start in copyStarts {
            let indices = sentences.indices.filter {
                sentences[$0].sentence.range.lowerBound >= start && sentences[$0].sentence.range.upperBound <= start + length
            }
            #expect(indices.count == firstCopy.count, "each copy splits as the first")
            let piece = StoredPiece(
                bookID: bookID, chapterIndex: 0,
                utf16Range: sentences[indices.first!].sentence.range.lowerBound..<sentences[indices.last!].sentence.range.upperBound,
                sentences: indices.map { StoredPiece.SentenceEntry(utf16Range: sentences[$0].sentence.range, hash: sentences[$0].hash!) },
                fingerprint: voice, duration: timing.duration, sentenceOffsets: timing.sentenceOffsets,
                byteCount: AzureAudio.mp3.count, createdAt: Date(timeIntervalSince1970: 1_000))
            pieces.append(piece)
            records[piece.id] = PieceRecord(
                piece: piece, fileName: "\(piece.id).mp3", state: .complete, speechStart: timing.speechStart,
                speechEnd: timing.speechEnd, speechLevelDBFS: timing.speechLevelDBFS)
        }
        let scheduler = SeamScheduler()
        scheduler.set(ChapterAudio(
            chapter: ChapterKey(bookID: bookID, chapterIndex: 0), sentences: sentences,
            voices: [VoiceCoverage(
                configID: "c", fingerprint: voice,
                coverage: CoverageMap(chapterIndex: 0, fingerprint: voice, sentences: sentences, pieces: pieces))],
            arriving: [], localOnly: [], revision: 1))

        let clock = ManualListeningClock(start: 0)
        let renderer = EngineAudioRenderer(offlineMaximumFrameCount: 512)
        let coordinator = PlaybackCoordinator(
            PlaybackCoordinator.Dependencies(
                scheduler: scheduler, bookText: book,
                pieces: SeamPieces(records: records, data: AzureAudio.mp3), renderer: renderer,
                localVoices: ScriptedLocalVoices(), positions: SeamPositions(), session: RecordingSession(),
                nowPlaying: RecordingNowPlaying(), remoteCommands: RecordingRemoteCommands(),
                backgroundTasks: RecordingBackgroundTasks(), diagnostics: InMemoryDiagnostics(), clock: clock),
            preferences: ListeningPreferences(speeds: .all(speed)))
        await coordinator.start()
        await coordinator.handleSchedulerEvent(.link(LinkStatus(
            activeConfigID: "c", activeVoice: voice, state: .healthy, outlook: .expected)))
        try await coordinator.open(bookID: bookID, at: .chapter(0))
        try await coordinator.play()
        await coordinator.settle()

        var run = Run(output: [], joins: [], highlightChanges: [])
        var lastItem: RenderItemID?
        var lastSentence = coordinator.snapshot.sentence?.sentenceIndex
        let expectedSeconds = Double(copies) * timing.duration + 5
        while Double(run.output.count) / Double(CanonicalAudio.sampleRate) < expectedSeconds {
            await waitForPulls(renderer)
            let frames = await renderer.renderOffline(frameCount: 512)
            if frames.isEmpty { break }
            run.output += frames
            let now = Double(run.output.count) / Double(CanonicalAudio.sampleRate)
            clock.advance(to: now)
            await coordinator.runDueWork()
            await coordinator.settle()
            if let item = await renderer.position()?.item, item != lastItem {
                if lastItem != nil { run.joins.append(now) }
                lastItem = item
            }
            let sentence = coordinator.snapshot.sentence?.sentenceIndex
            if sentence != lastSentence, let sentence {
                run.highlightChanges.append((now, sentence))
                lastSentence = sentence
            }
            if coordinator.snapshot.state == .ended { break }
        }
        await coordinator.closeBook()
        return run
    }

    static func waitForPulls(_ renderer: EngineAudioRenderer) async {
        for _ in 0..<2_000 {
            let items = await renderer.snapshot().items
            if items.allSatisfy({ $0.sourceIsDone || $0.isWaitingForRoom }) { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    // MARK: - Measuring

    nonisolated static let windowSamples = CanonicalAudio.sampleRate / 100
    nonisolated static let silenceDBFS = -45.0

    /// Silence runs of the output (10 ms windows under `silenceDBFS`), in output seconds.
    nonisolated static func silences(_ output: [Float]) -> [ClosedRange<TimeInterval>] {
        var runs: [ClosedRange<TimeInterval>] = []
        var start: Int?
        let windows = output.count / windowSamples
        for window in 0..<windows {
            let slice = output[(window * windowSamples)..<((window + 1) * windowSamples)]
            let meanSquare = slice.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(windowSamples)
            let silent = meanSquare <= 0 || 10 * log10(meanSquare) < silenceDBFS
            if silent, start == nil { start = window }
            if !silent, let begun = start {
                runs.append(Double(begun) / 100...Double(window) / 100)
                start = nil
            }
        }
        if let begun = start { runs.append(Double(begun) / 100...Double(windows) / 100) }
        return runs
    }

    /// Peak and largest neighbor step inside a silence run, 5 ms in from each end.
    static func interior(_ output: [Float], _ gap: ClosedRange<TimeInterval>) -> (peak: Float, step: Float) {
        let rate = Double(CanonicalAudio.sampleRate)
        let lower = max(Int((gap.lowerBound + 0.005) * rate), 1)
        let upper = min(Int((gap.upperBound - 0.005) * rate), output.count)
        guard lower < upper else { return (0, 0) }
        var peak: Float = 0
        var step: Float = 0
        for index in lower..<upper {
            peak = max(peak, abs(output[index]))
            step = max(step, abs(output[index] - output[index - 1]))
        }
        return (peak, step)
    }

    static func median(_ values: [TimeInterval]) -> TimeInterval {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    /// Six copies, a paragraph break after copies 1 and 3: joins 0, 2, 4 inside a paragraph,
    /// 1 and 3 between paragraphs. Each copy has one inner sentence end (。), which is the
    /// voice's own pause to compare a join with.
    /// At 2x as at 1x: the speed is synthesized, so the output is the stored audio at 1x
    /// (it was time-stretched, up to 2.5x here).
    @Test(arguments: [1.0, 2.0])
    func joinsOfAChapterAreSeamless(speed: Double) async throws {
        let breaks: Set<Int> = [1, 3]
        let run = try await Self.render(copies: 6, paragraphBreaks: breaks, speed: speed)
        try #require(run.joins.count == 5)
        let runs = Self.silences(run.output).filter { $0.upperBound - $0.lowerBound >= 0.12 }
        func atJoin(_ gap: ClosedRange<TimeInterval>) -> Bool {
            run.joins.contains { $0 >= gap.lowerBound - 0.3 && $0 <= gap.upperBound + 0.3 }
        }
        // The voice's sentence pauses inside the pieces (commas pause under 0.25 s at 1x).
        let sentencePauses = runs.filter { !atJoin($0) && $0.upperBound - $0.lowerBound > 0.25
            && $0.upperBound - $0.lowerBound < 1.5 }
        let natural = Self.median(sentencePauses.map { $0.upperBound - $0.lowerBound })
        let naturalStep = sentencePauses.map { Self.interior(run.output, $0).step }.max() ?? 0
        var lines = [String(format: "speed %.1f: sentence pause inside a piece %.3f s (%d of them)", speed, natural, sentencePauses.count)]
        for (index, join) in run.joins.enumerated() {
            let gap = try #require(runs.first { $0.lowerBound - 0.3 <= join && join <= $0.upperBound + 0.3 })
            let length = gap.upperBound - gap.lowerBound
            let interior = Self.interior(run.output, gap)
            let kind = breaks.contains(index) ? "between paragraphs" : "inside a paragraph"
            lines.append(String(format: "join %d %@: pause %.3f s, peak %.4f, step %.4f", index, kind, length, interior.peak, interior.step))
            // No click in the pause: no step larger than the voice's own pauses have.
            #expect(interior.step <= max(2 * naturalStep, 0.01), "join \(index): step \(interior.step)")
            // A join inside a paragraph pauses as long as the voice does after a sentence.
            if !breaks.contains(index) {
                #expect(abs(length - natural) <= 0.25 * natural,
                        "join \(index) inside a paragraph pauses \(length) s; the voice pauses \(natural) s after a sentence")
            }
        }
        // The highlight moves at the speech onset it belongs to.
        let onsets = runs.map(\.upperBound)
        for change in run.highlightChanges {
            let nearest = onsets.min { abs($0 - change.time) < abs($1 - change.time) } ?? 0
            #expect(abs(nearest - change.time) <= 0.15, "highlight to \(change.sentence) at \(change.time) s, onset \(nearest) s")
        }
        print(lines.joined(separator: "\n"))
    }
}

// MARK: - Fakes

final class SeamScheduler: SynthesisScheduling {
    private let audio = Mutex<[ChapterKey: ChapterAudio]>([:])
    private let broadcaster = StreamBroadcaster<SchedulerEvent>()

    func update(_ demand: ListeningDemand) async {}
    func trigger(_ trigger: SchedulerTrigger) async {}
    func events() async -> AsyncStream<SchedulerEvent> { broadcaster.subscribe() }
    func chapterAudio(for chapter: ChapterKey) async -> ChapterAudio? { audio.withLock { $0[chapter] } }
    func forgetBook(_ bookID: String) async {}

    func set(_ chapterAudio: ChapterAudio) { audio.withLock { $0[chapterAudio.chapter] = chapterAudio } }
}

struct SeamBytes: PieceByteSource {
    let data: Data

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        guard offset < data.count else { return Data() }
        return data.subdata(in: offset..<min(data.count, offset + maxLength))
    }

    func progress() async -> PieceByteProgress { PieceByteProgress(availableBytes: data.count, hasEnded: true) }
}

final class SeamPieces: PieceAudioSource {
    let records: [UUID: PieceRecord]
    let data: Data

    init(records: [UUID: PieceRecord], data: Data) {
        self.records = records
        self.data = data
    }

    func bytes(for pieceID: UUID) async throws(PieceReadError) -> any PieceByteSource {
        guard records[pieceID] != nil else { throw .removed }
        return SeamBytes(data: data)
    }

    func record(of pieceID: UUID) async -> PieceRecord? { records[pieceID] }
    func markPlayed(_ pieceIDs: [UUID], behind: BufferSettings.Behind) async {}
}

final class SeamPositions: ListeningPositionStore {
    func save(_ position: StoredListeningPosition, bookID: String) async throws {}
    func position(bookID: String) async throws -> StoredListeningPosition? { nil }
    func positions(bookID: String) async throws -> StoredBookPositions { StoredBookPositions() }
    func clear(bookID: String, reading: StopReading?) async throws {}
}

/// Review measurement: how long the voice's own pauses at sentence-final punctuation are in
/// the real Azure answers the M0 spike kept (local only; skipped when absent), next to the
/// pause `CloudItemPlanner` leaves at a join inside a paragraph after such an answer.
@Suite struct ReviewJoinPauseTests {
    static let spikeAudio = TestContent.repository.appendingPathComponent("TestFixtures/local/spike-audio")

    @Test(arguments: ["A_80_run1", "A_300_run1", "A_700_run1", "A_1000_run1"])
    func aJoinInsideAParagraphKeepsTheVoicesSentencePause(name: String) async throws {
        let mp3URL = Self.spikeAudio.appendingPathComponent("\(name).mp3")
        let textURL = Self.spikeAudio.appendingPathComponent("\(name).txt")
        guard let mp3 = try? Data(contentsOf: mp3URL), let text = try? String(contentsOf: textURL, encoding: .utf8) else { return }
        // Sentence-final marks in the text: the voice's long pauses.
        let finals = text.filter { "。！？".contains($0) }.count
        let analyzed = try await PieceAnalyzer(
            bytes: SeamBytes(data: mp3), sentences: [AlignmentSentence(characterCount: text.count)]).analyze()
        let inner = analyzed.silences.filter { $0.start > 0.2 && $0.end < analyzed.duration - 0.05 }
            .map(\.duration).sorted(by: >)
        // The longest inner pauses, as many as the text has sentence ends before its last.
        let sentencePauses = Array(inner.prefix(max(finals - 1, 1))).sorted()
        let median = sentencePauses[sentencePauses.count / 2]
        // The earlier piece keeps its own padding after sentence-final punctuation and stops
        // `keptTrailingSilenceSeconds` after its speech otherwise; the later one is entered
        // `keptLeadSilenceSeconds` before its speech.
        let trailing = AlignmentSentence(ttsText: text).endsWithSentenceFinalPunctuation
            ? analyzed.trailingSilence : JoinPolicy.keptTrailingSilenceSeconds
        let join = trailing + JoinPolicy.keptLeadSilenceSeconds
        print(String(format: "%@: lead %.3f s, trailing %.3f s, untrimmed join %.3f s, trimmed join %.3f s; %d sentence pauses: median %.3f, min %.3f, max %.3f",
                     name, analyzed.leadSilence, analyzed.trailingSilence, analyzed.leadSilence + analyzed.trailingSilence,
                     join, sentencePauses.count, median, sentencePauses.first ?? 0, sentencePauses.last ?? 0))
        #expect(abs(join - median) <= 0.25 * median,
                "a join inside a paragraph leaves \(join) s where this voice pauses \(median) s after a sentence")
    }
}

/// Review measurement: the pause between two on-device sentences, each rendered on its own,
/// given its sentence pause as the coordinator gives it (`LocalSpeech.withSentencePause`)
/// and queued back to back (PLAN 6.7 hand-off step 2), next to the voice's own pause when
/// it speaks both in one utterance. Skipped when no zh-CN voice is installed.
@Suite struct ReviewOnDeviceJoinTests {
    static func edges(_ samples: [Float]) -> (lead: TimeInterval, trailing: TimeInterval) {
        let runs = ReviewJoinSeamTests.silences(samples)
        let total = Double(samples.count) / Double(CanonicalAudio.sampleRate)
        let lead = runs.first.map { $0.lowerBound < 0.005 ? $0.upperBound : 0 } ?? 0
        let trailing = runs.last.map { $0.upperBound > total - 0.011 ? total - $0.lowerBound : 0 } ?? 0
        return (lead, trailing)
    }

    @Test func consecutiveOnDeviceSentencesKeepTheVoicesSentencePause() async throws {
        // At 1x throughout: `render(_:voiceID:)` speaks at the voice's normal speed.
        let provider = SystemVoiceProvider()
        guard let voice = LocalVoiceSelection.candidates(
            installed: await provider.installedVoices(), preferredID: nil, language: "zh-CN", excluding: []).first
        else { return }
        let first = "我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。"
        let second = "时候既然是深冬，天气又阴晦了。"
        let one = LocalSpeech.withSentencePause(try await provider.render(first, voiceID: voice.id), after: first).samples
        let two = try await provider.render(second, voiceID: voice.id).samples
        let both = try await provider.render(first + second, voiceID: voice.id).samples
        let a = Self.edges(one)
        let b = Self.edges(two)
        let joined = a.trailing + b.lead
        let inner = ReviewJoinSeamTests.silences(both).filter { $0.lowerBound > 0.2 && $0.upperBound < Double(both.count) / 24_000 - 0.2 }
            .map { $0.upperBound - $0.lowerBound }.max() ?? 0
        print(String(format: "%@: sentence 1 lead %.3f trailing %.3f; sentence 2 lead %.3f trailing %.3f; queued back to back %.3f s; in one utterance %.3f s",
                     voice.id, a.lead, a.trailing, b.lead, b.trailing, joined, inner))
        #expect(abs(joined - inner) <= 0.25 * inner, "two on-device sentences queued back to back pause \(joined) s; the voice pauses \(inner) s")
    }
}
