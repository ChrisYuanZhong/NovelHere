import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import ListeningTestSupport
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// PLAN 6.4 rule 3 and the join figures of `JoinPolicy`, on the planner alone.
@Suite struct CloudItemPlannerTests {
    /// Two paragraphs: sentences 0-2 and 3-5, ten characters each; sentence 4 has nothing
    /// to say. None ends with sentence-final punctuation (sentences cut by length).
    static let sentences = sentences(ending: "")

    /// The same sentences ending with "。".
    static let finishedSentences = sentences(ending: "。")

    static func sentences(ending: String) -> [TTSSentence] {
        (0..<6).map { index in
            TTSSentence(
                sentence: Sentence(range: index * 10..<index * 10 + 10, paragraphIndex: index < 3 ? 0 : 1),
                ttsText: index == 4 ? "" : "句子\(index)\(ending)")
        }
    }

    /// Entries at 0.13, 2.13, 4.13 ... s; `points` says which are entry points.
    static func layout(entries: Int, points: [Bool]? = nil) -> PieceLayout {
        PieceLayout(
            pieceID: UUID(), configID: "c", voiceName: "v", isArriving: false,
            entryStarts: (0..<entries).map { 0.13 + Double($0) * 2 },
            entryPoints: points ?? (0..<entries).map { _ in true })
    }

    static func input(
        layout: PieceLayout, entry: Int, run: [Int], from: CloudItemPlanner.Entry = .unitStart, joins: Bool = false,
        speechStart: TimeInterval? = 0.13, speechEnd: TimeInterval? = nil, title: Int? = nil,
        sentences: [TTSSentence] = sentences
    ) -> CloudItemPlanner.Input {
        CloudItemPlanner.Input(
            sentences: sentences, layout: layout, entryIndex: entry, runSentences: run, speechStart: speechStart,
            speechEnd: speechEnd, entry: from, followsCloudPiece: joins, lastTitleSentence: title)
    }

    @Test func aPieceIsEnteredAtItsStartWithoutAFade() throws {
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: Self.layout(entries: 3), entry: 0, run: [0, 1, 2])))
        #expect(plan.firstEntry == 0)
        #expect(plan.sentences == [0, 1, 2])
        #expect(plan.startSample == 0)
        #expect(plan.fadeInSamples == 0)
        #expect(plan.endSample == nil)
    }

    @Test func insideAPieceAudioIsEnteredAtAnEntryPointWithAShortFade() throws {
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: Self.layout(entries: 3), entry: 1, run: [1, 2])))
        #expect(plan.firstEntry == 1)
        #expect(plan.startSample == CanonicalAudio.sampleCount(forSeconds: 2.13))
        #expect(plan.fadeInSamples == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds))
    }

    @Test func neverAtABareEstimate() throws {
        // Entry 2 is an estimate: the item starts at the entry point before it, and its
        // sentences begin there.
        let layout = Self.layout(entries: 3, points: [true, true, false])
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: layout, entry: 2, run: [2])))
        #expect(plan.firstEntry == 1)
        #expect(plan.sentences == [1, 2])
        #expect(plan.startSample == CanonicalAudio.sampleCount(forSeconds: 2.13))
        // Only the piece start: back to it.
        let start = try #require(CloudItemPlanner.plan(
            Self.input(layout: Self.layout(entries: 3, points: [true, false, false]), entry: 2, run: [2])))
        #expect(start.firstEntry == 0)
        #expect(start.sentences == [0, 1, 2])
        #expect(start.startSample == 0)
        // Taking over from another source, not at all: that would say entry 1 again.
        #expect(CloudItemPlanner.plan(Self.input(layout: layout, entry: 2, run: [2], from: .entryPoint)) == nil)
        #expect(CloudItemPlanner.plan(Self.input(layout: layout, entry: 2, run: [2], from: .detectedPause)) == nil)
    }

    @Test func aJoinInsideAParagraphAfterAShortPauseTrimsThePaddingOnBothSides() throws {
        // The earlier piece ends the run at its last entry, a sentence cut by length; the
        // next sentence is in the same paragraph: it stops `keptTrailingSilenceSeconds` after
        // its speech end.
        let earlier = try #require(CloudItemPlanner.plan(
            Self.input(layout: Self.layout(entries: 2), entry: 0, run: [0, 1], speechEnd: 4.0)))
        #expect(earlier.endSample == CanonicalAudio.sampleCount(forSeconds: 4.0 + JoinPolicy.keptTrailingSilenceSeconds))
        // The later one, joining, enters `keptLeadSilenceSeconds` before its speech start.
        let later = try #require(CloudItemPlanner.plan(
            Self.input(layout: Self.layout(entries: 1), entry: 0, run: [2], joins: true, speechStart: 0.13)))
        #expect(later.startSample == CanonicalAudio.sampleCount(forSeconds: 0.13 - JoinPolicy.keptLeadSilenceSeconds))
        #expect(later.fadeInSamples == 0)
    }

    @Test func aJoinInsideAParagraphAfterASentenceEndKeepsTheEarlierPiecesPadding() throws {
        // Sentence 1 ends with "。": the padding after it is the voice's sentence pause.
        let earlier = try #require(CloudItemPlanner.plan(Self.input(
            layout: Self.layout(entries: 2), entry: 0, run: [0, 1], speechEnd: 4.0, sentences: Self.finishedSentences)))
        #expect(earlier.endSample == nil)
        // The later one is entered `keptLeadSilenceSeconds` before its speech start all the
        // same: the pause is the earlier piece's.
        let later = try #require(CloudItemPlanner.plan(Self.input(
            layout: Self.layout(entries: 1), entry: 0, run: [2], joins: true, speechStart: 0.13,
            sentences: Self.finishedSentences)))
        #expect(later.startSample == CanonicalAudio.sampleCount(forSeconds: 0.13 - JoinPolicy.keptLeadSilenceSeconds))
    }

    /// Real Azure audio (A_80, Lu Xun, public domain): two copies of the answer in one
    /// paragraph, one stored piece each. The pause the two plans leave at the join is as long
    /// as the voice's own pause after the answer's first sentence, within the 25 % the review
    /// allowed (M2 "≤ 1 audible seam per 50 joins"); a trim to 0.40 s was 45 % short.
    @Test func aJoinInsideAParagraphPausesAsLongAsTheVoiceDoesAfterASentence() async throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let mp3 = try Data(contentsOf: fixtures.appending(path: "A_80_run1.mp3"))
        let text = try String(contentsOf: fixtures.appending(path: "A_80_run1.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let book = InMemoryBookText()
        book.add(bookID: "b", metadata: BookMetadata(title: "故乡", author: nil, language: "zh-CN"),
                 chapters: [ChapterContent(title: "故乡", text: text + text)])
        let sentences = try await book.chapter(bookID: "b", index: 0).sentences(speakingTitle: true)
        try #require(sentences.count == 4)
        let analyzed = try await PieceAnalyzer(
            bytes: DataBytes(data: mp3), sentences: sentences[0..<2].map { AlignmentSentence(ttsText: $0.ttsText) }).analyze()
        let timing = analyzed.wholeTiming()
        let offsets = try #require(timing.sentenceOffsets)
        let speechStart = try #require(timing.speechStart)
        let speechEnd = try #require(timing.speechEnd)
        let layout = PieceLayout(
            pieceID: UUID(), configID: "c", voiceName: "v", isArriving: false, entryStarts: offsets.map(\.time),
            entryPoints: offsets.map(\.isEntryPoint))
        func plan(_ run: [Int], joins: Bool) -> CloudItemPlan? {
            CloudItemPlanner.plan(CloudItemPlanner.Input(
                sentences: sentences, layout: layout, entryIndex: 0, runSentences: run, speechStart: speechStart,
                speechEnd: speechEnd, entry: .unitStart, followsCloudPiece: joins, lastTitleSentence: nil))
        }
        let earlier = try #require(plan([0, 1], joins: false))
        let later = try #require(plan([2, 3], joins: true))
        let earlierEnd = earlier.endSample.map(CanonicalAudio.seconds(forSamples:)) ?? timing.duration
        let join = (earlierEnd - speechEnd) + (speechStart - CanonicalAudio.seconds(forSamples: later.startSample))
        // The voice's pause after the first sentence: the silence its second one starts in.
        let pause = try #require(analyzed.silences.first { $0.start <= offsets[1].time && offsets[1].time <= $0.end })
        #expect(abs(join - pause.duration) <= 0.25 * pause.duration,
                "the join pauses \(join) s; the voice pauses \(pause.duration) s after a sentence")
    }

    @Test func aJoinAtAParagraphEndOrAFreshStartKeepsThePadding() throws {
        // Sentence 2 ends its paragraph: the pause between paragraphs stays whole.
        let end = try #require(CloudItemPlanner.plan(
            Self.input(layout: Self.layout(entries: 1), entry: 0, run: [2], speechEnd: 2.0)))
        #expect(end.endSample == nil)
        // Sentence 3 begins one; and a start after a seek is not a join.
        let paragraph = try #require(CloudItemPlanner.plan(Self.input(layout: Self.layout(entries: 1), entry: 0, run: [3], joins: true)))
        #expect(paragraph.startSample == 0)
        let fresh = try #require(CloudItemPlanner.plan(Self.input(layout: Self.layout(entries: 1), entry: 0, run: [1], joins: false)))
        #expect(fresh.startSample == 0)
    }

    @Test func aRunThatStopsBeforeThePieceEndsStopsWhereTheNextEntryStarts() throws {
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: Self.layout(entries: 3), entry: 0, run: [0, 1])))
        #expect(plan.endSample == CanonicalAudio.sampleCount(forSeconds: 4.13))
    }

    /// The layouts here are made by hand: every entry point in them stands for a pause the
    /// aligner detected (`detectedEntryPoints` is `entryPoints`). A stored piece's layout
    /// can also have entry points at estimates: `aTitlePauseIsPutOnlyInADetectedPause`.
    @Test func aSpokenTitleEndsItsItem() throws {
        // Title = sentence 0; the body is entered at its own detected pause after the title pause.
        let plan = try #require(CloudItemPlanner.plan(
            Self.input(layout: Self.layout(entries: 3), entry: 0, run: [0, 1, 2], title: 0)))
        #expect(plan.sentences == [0])
        #expect(plan.endsTitle)
        #expect(plan.endSample == CanonicalAudio.sampleCount(forSeconds: 2.13))
        // Without a detected pause after it, the title plays on into the body, with no pause.
        let joined = try #require(CloudItemPlanner.plan(
            Self.input(layout: Self.layout(entries: 3, points: [true, false, true]), entry: 0, run: [0, 1, 2], title: 0)))
        #expect(joined.sentences == [0, 1, 2])
        #expect(!joined.endsTitle)
    }

    /// A stored piece whose aligner found no pause after the title (offsets [1, 0, 0],
    /// title = sentence 0): `boundedUnits` makes entry 1 or 2 an entry point at an estimate,
    /// for entering audio. The title pause is not put there, where it could fall inside a
    /// word: the title plays on into the body during continuous listening, however many
    /// entries the piece has.
    @Test(arguments: [3, 4])
    func aTitlePauseIsPutOnlyInADetectedPause(entryCount: Int) throws {
        let entries = (0..<entryCount).map {
            StoredPiece.SentenceEntry(utf16Range: $0 * 10..<$0 * 10 + 10, hash: Self.sentences[$0].hash!)
        }
        let offsets = (0..<entryCount).map { StoredPiece.SentenceOffset(time: 0.13 + Double($0) * 2, confidence: $0 == 0 ? 1 : 0) }
        let piece = StoredPiece(
            bookID: "b", chapterIndex: 0, utf16Range: 0..<entryCount * 10, sentences: entries, fingerprint: Fixture.voice,
            duration: 0.77 + Double(entryCount) * 2, sentenceOffsets: offsets, byteCount: 10, createdAt: Fixture.created)
        let layout = PieceLayout(stored: piece, configID: "c")
        #expect(layout.detectedEntryPoints == (0..<entryCount).map { $0 == 0 })
        #expect(layout.entryPoints != layout.detectedEntryPoints)
        let run = Array(0..<entryCount)
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: layout, entry: 0, run: run, title: 0)))
        #expect(plan.sentences == run)
        #expect(!plan.endsTitle)
    }

    @Test func sentencesWithoutADetectedSilenceBetweenThemAreReadAsOneUnit() throws {
        // Entry 1 starts at a bare estimate: entries 0 and 1 are one unit, entry 2 the next.
        let layout = Self.layout(entries: 3, points: [true, false, true])
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: layout, entry: 0, run: [0, 1, 2])))
        #expect(CloudItemPlanner.runIndex(atSeconds: 3, plan: plan, layout: layout) == 0)
        #expect(CloudItemPlanner.nextUnitIndex(after: 0, plan: plan, layout: layout) == 2)
        #expect(CloudItemPlanner.runIndex(atSeconds: 4.2, plan: plan, layout: layout) == 2)
        #expect(CloudItemPlanner.nextUnitIndex(after: 2, plan: plan, layout: layout) == nil)
        // While the response arrives, the estimates count (PLAN 6.7 rule 5).
        let arriving = PieceLayout(
            pieceID: layout.pieceID, configID: "c", voiceName: "v", isArriving: true, entryStarts: layout.entryStarts,
            entryPoints: layout.entryPoints)
        #expect(CloudItemPlanner.runIndex(atSeconds: 3, plan: plan, layout: arriving) == 1)
        #expect(CloudItemPlanner.nextUnitIndex(after: 0, plan: plan, layout: arriving) == 1)
    }

    @Test func theSentencePlayingIsTheLastEntryThatHasStarted() throws {
        let layout = Self.layout(entries: 3)
        let plan = try #require(CloudItemPlanner.plan(Self.input(layout: layout, entry: 0, run: [0, 1, 2])))
        #expect(CloudItemPlanner.runIndex(atSeconds: 0, plan: plan, layout: layout) == 0)
        #expect(CloudItemPlanner.runIndex(atSeconds: 2.11, plan: plan, layout: layout) == 0)
        #expect(CloudItemPlanner.runIndex(atSeconds: 2.125, plan: plan, layout: layout) == 1)
        #expect(CloudItemPlanner.runIndex(atSeconds: 9, plan: plan, layout: layout) == 2)
    }

    @Test func aStoredRunCountsSpokenSentencesOnly() {
        #expect(CloudItemPlanner.spokenRun(from: 3, count: 2, in: Self.sentences) == [3, 5])
        #expect(CloudItemPlanner.spokenRun(from: 5, count: 3, in: Self.sentences) == [5])
    }

    /// A piece that could not be aligned: its duration shared out by sentence length, and
    /// no unit longer than two sentences (`boundedUnits`).
    @Test func aStoredPieceWithoutOffsetsIsEnteredAtItsStartAndEveryOtherEntry() {
        let entries = (0..<3).map { StoredPiece.SentenceEntry(utf16Range: $0 * 10..<$0 * 10 + 10, hash: Self.sentences[$0].hash!) }
        let piece = StoredPiece(
            bookID: "b", chapterIndex: 0, utf16Range: 0..<30, sentences: entries, fingerprint: Fixture.voice, duration: 6,
            byteCount: 10, createdAt: Fixture.created)
        let layout = PieceLayout(stored: piece, configID: "c")
        #expect(layout.entryPoints == [true, true, false])
        #expect(layout.entryStarts == [0, 2, 4])
    }

    /// Decision 81: no unit of a stored piece lasts more than two sentences, whatever the
    /// aligner found. Walking back from the piece's end, an entry two or more entries
    /// before the next entry point becomes one; detected ones stay, and a unit of two
    /// stays a unit.
    @Test func aStoredUnitLastsAtMostTwoSentences() {
        let t = true, f = false
        #expect(PieceLayout.boundedUnits([t, f, f, f, f, f, f, f, f, f]) == [t, f, t, f, t, f, t, f, t, f])
        #expect(PieceLayout.boundedUnits([t, f, t, f, t]) == [t, f, t, f, t])
        #expect(PieceLayout.boundedUnits([t, f, f, t]) == [t, t, f, t])
        #expect(PieceLayout.boundedUnits([t, t, t]) == [t, t, t])
        #expect(PieceLayout.boundedUnits([t]) == [t])
        #expect(PieceLayout.boundedUnits([t, f]) == [t, f])
        // Through a stored piece's offsets: confidence 0 everywhere after the start.
        let entries = (0..<4).map { StoredPiece.SentenceEntry(utf16Range: $0 * 10..<$0 * 10 + 10, hash: Self.sentences[$0].hash!) }
        let offsets = (0..<4).map { StoredPiece.SentenceOffset(time: 0.13 + Double($0) * 2, confidence: $0 == 0 ? 1 : 0) }
        let piece = StoredPiece(
            bookID: "b", chapterIndex: 0, utf16Range: 0..<40, sentences: entries, fingerprint: Fixture.voice, duration: 8.77,
            sentenceOffsets: offsets, byteCount: 10, createdAt: Fixture.created)
        let layout = PieceLayout(stored: piece, configID: "c")
        #expect(layout.entryPoints == [t, f, t, f])
        #expect(layout.detectedEntryPoints == [t, f, f, f])
        // A seek enters at the estimate of entry 2, with the fade-in.
        let plan = CloudItemPlanner.plan(Self.input(layout: layout, entry: 2, run: [2, 3]))
        #expect(plan?.startSample == CanonicalAudio.sampleCount(forSeconds: 4.13))
        #expect(plan?.fadeInSamples == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds))
        // An arriving response keeps the aligner's own entry points: its promoted estimates
        // and its detected pauses are the same thing (decision 85).
        let arriving = PieceLayout(
            arriving: ArrivingPiece(
                pieceID: UUID(), configID: "c", fingerprint: Fixture.voice, sentenceRange: 0..<4, spokenSentences: [0, 1, 2, 3],
                bytes: EmptyBytes(), provisionalOffsets: offsets),
            sentences: Self.sentences)
        #expect(arriving.entryPoints == [t, f, f, f])
        #expect(arriving.detectedEntryPoints == arriving.entryPoints)
    }

    /// Decision 83, the hand-back rule (kept by decision 85): after the on-device voice or a
    /// hand-off, cloud audio takes over again only at its piece's first sentence or at an
    /// entry point the aligner detected, never at a promoted estimate (`boundedUnits`),
    /// where the cut could fall inside a word that the on-device voice has already said. A
    /// join of two sources with no hand-off between them may use the promoted estimate,
    /// never a bare one.
    @Test func theCloudVoiceTakesOverOnlyAtAPieceStartOrADetectedPause() throws {
        let t = true, f = false
        let entries = (0..<4).map { StoredPiece.SentenceEntry(utf16Range: $0 * 10..<$0 * 10 + 10, hash: Self.finishedSentences[$0].hash!) }
        // Entry 3 is a detected pause; entries 1 and 2 are estimates, and `boundedUnits`
        // promotes entry 1.
        let offsets = (0..<4).map {
            StoredPiece.SentenceOffset(time: 0.13 + Double($0) * 2, confidence: [0, 3].contains($0) ? 1 : 0)
        }
        let piece = StoredPiece(
            bookID: "b", chapterIndex: 0, utf16Range: 0..<40, sentences: entries, fingerprint: Fixture.voice, duration: 8.77,
            sentenceOffsets: offsets, byteCount: 10, createdAt: Fixture.created)
        let layout = PieceLayout(stored: piece, configID: "c")
        #expect(layout.detectedEntryPoints == [t, f, f, t])
        #expect(layout.entryPoints == [t, t, f, t])
        let sentences = Self.finishedSentences
        // Taking over from the on-device voice: never at the promoted estimate, nor at a
        // bare estimate.
        for entry in [1, 2] {
            #expect(CloudItemPlanner.plan(Self.input(
                layout: layout, entry: entry, run: Array(entry..<4), from: .detectedPause, sentences: sentences)) == nil)
        }
        // At the detected pause, with the fade-in; at the piece's start, without one.
        let atPause = try #require(CloudItemPlanner.plan(Self.input(
            layout: layout, entry: 3, run: [3], from: .detectedPause, sentences: sentences)))
        #expect(atPause.firstEntry == 3)
        #expect(atPause.startSample == CanonicalAudio.sampleCount(forSeconds: 6.13))
        #expect(atPause.fadeInSamples == CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds))
        let atStart = try #require(CloudItemPlanner.plan(Self.input(
            layout: layout, entry: 0, run: Array(0..<4), from: .detectedPause, sentences: sentences)))
        #expect(atStart.startSample == 0)
        #expect(atStart.fadeInSamples == 0)
        // A seek or a resume is a fresh start: it may use the promoted estimate.
        let seek = try #require(CloudItemPlanner.plan(Self.input(layout: layout, entry: 1, run: Array(1..<4), sentences: sentences)))
        #expect(seek.firstEntry == 1)
        #expect(seek.startSample == CanonicalAudio.sampleCount(forSeconds: 2.13))
        // A join of two sources with no hand-off between them: the promoted estimate, at
        // exactly the sentence asked for; at the bare estimate of entry 2, nothing (backing
        // up would say entry 1 again).
        let join = try #require(CloudItemPlanner.plan(Self.input(
            layout: layout, entry: 1, run: Array(1..<4), from: .entryPoint, sentences: sentences)))
        #expect(join.firstEntry == 1)
        #expect(join.sentences == [1, 2, 3])
        #expect(CloudItemPlanner.plan(Self.input(
            layout: layout, entry: 2, run: Array(2..<4), from: .entryPoint, sentences: sentences)) == nil)
    }
}

private struct EmptyBytes: PieceByteSource {
    func read(at offset: Int, maxLength: Int) async throws -> Data { Data() }
}
