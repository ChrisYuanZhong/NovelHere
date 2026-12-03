import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning

@Suite struct PieceRecordTests {
    static let voice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")

    /// Three sentences of 10 UTF-16 units each, as planned and not yet received.
    static func planned() -> PieceRecord {
        let entries = (0..<3).map {
            StoredPiece.SentenceEntry(utf16Range: ($0 * 10)..<($0 * 10 + 10), hash: SentenceHash(ttsText: "sentence \($0)"))
        }
        let piece = StoredPiece(
            bookID: "book", chapterIndex: 4, utf16Range: 0..<30, sentences: entries, fingerprint: voice,
            duration: 0, byteCount: 0, createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        return PieceRecord(piece: piece, fileName: "book/4/\(piece.id.uuidString).mp3", state: .partial)
    }

    static func offsets(_ times: [TimeInterval], confidence: Double = 0.9) -> [StoredPiece.SentenceOffset] {
        times.map { StoredPiece.SentenceOffset(time: $0, confidence: confidence) }
    }

    @Test func completingFillsInWhatTheResponseBrought() {
        let record = Self.planned()
        let timing = PieceTiming(
            duration: 6.84, sentenceOffsets: Self.offsets([0.13, 2.2, 4.4]), speechStart: 0.13, speechEnd: 6.2,
            speechLevelDBFS: -21.5)
        let done = record.completed(timing: timing, byteCount: 41_040)
        #expect(done.speechLevelDBFS == -21.5)
        #expect(record.speechLevelDBFS == nil)
        #expect(done.state == .complete)
        #expect(done.id == record.id)
        #expect(done.fileName == record.fileName)
        #expect(done.piece.duration == 6.84)
        #expect(done.piece.byteCount == 41_040)
        #expect(done.piece.sentenceOffsets == timing.sentenceOffsets)
        #expect(done.speechStart == 0.13)
        #expect(done.speechEnd == 6.2)
        #expect(done.piece.sentences == record.piece.sentences)
        #expect(done.piece.utf16Range == 0..<30)
        // The planned record is what a partial piece looks like.
        #expect(record.state == .partial)
        #expect(record.piece.duration == 0)
        #expect(record.piece.sentenceOffsets == nil)
    }

    @Test func offsetsThatDoNotMatchTheSentencesAreDropped() {
        let timing = PieceTiming(duration: 6.84, sentenceOffsets: Self.offsets([0.13, 2.2]))
        let done = Self.planned().completed(timing: timing, byteCount: 41_040)
        #expect(done.piece.sentenceOffsets == nil)
        #expect(done.piece.duration == 6.84)
        // Without offsets the piece still shares its duration out by sentence length.
        #expect(abs(done.piece.duration(ofEntry: 1) - 2.28) < 1e-9)
    }

    @Test func salvageShrinksThePieceToWhatWasKept() {
        let record = Self.planned()
        let salvage = SalvagedAudio(
            utf16Range: 0..<20, sentences: Array(record.piece.sentences.prefix(2)), byteCount: 26_352,
            timing: PieceTiming(duration: 4.392, sentenceOffsets: Self.offsets([0.13, 2.2]), speechStart: 0.13))
        let kept = record.salvaged(salvage)
        #expect(kept.speechStart == 0.13)
        #expect(kept.state == .complete)
        #expect(kept.id == record.id)
        #expect(kept.piece.utf16Range == 0..<20)
        #expect(kept.piece.sentences.count == 2)
        #expect(kept.piece.sentenceOffsets?.count == 2)
        #expect(kept.piece.duration == 4.392)
        #expect(kept.piece.byteCount == 26_352)
        // The cut is on a frame boundary of the default stream.
        #expect(MP3StreamFormat.azureDefault.byteCount(keepingSeconds: 4.392) == 26_352)
    }

    /// A silent 200, or a piece rejected twice: the row stays so that the same voice is not
    /// asked (and billed) for it again after a restart, and it has no audio.
    @Test func anUnusablePieceIsARowWithoutAudio() {
        let record = Self.planned()
        let done = record.completed(
            timing: PieceTiming(
                duration: 0.3, sentenceOffsets: Self.offsets([0, 0.1, 0.2]), speechStart: 0, speechEnd: 0.3,
                speechLevelDBFS: -70),
            byteCount: 1_800)
        for source in [record, done] {
            let unusable = source.markedUnusable()
            #expect(unusable.state == .unusable)
            #expect(unusable.id == record.id)
            #expect(unusable.fileName == record.fileName)
            #expect(unusable.piece.sentences == record.piece.sentences)
            #expect(unusable.piece.utf16Range == record.piece.utf16Range)
            #expect(unusable.piece.fingerprint == Self.voice)
            #expect(unusable.piece.byteCount == 0)
            #expect(unusable.piece.duration == 0)
            #expect(unusable.piece.sentenceOffsets == nil)
            #expect(unusable.speechStart == nil)
            #expect(unusable.speechEnd == nil)
            #expect(unusable.speechLevelDBFS == nil)
        }
        #expect(PieceState.allCases.map(\.rawValue) == ["partial", "complete", "unusable"])
    }

    /// What reconciliation and the size cap read: everything but the sentences.
    @Test func summaryIsTheRowWithoutItsSentences() {
        var record = Self.planned().completed(
            timing: PieceTiming(duration: 6.84, sentenceOffsets: Self.offsets([0.13, 2.2, 4.4])), byteCount: 41_040)
        record.piece.isPinned = true
        record.piece.lastPlayed = Date(timeIntervalSince1970: 1_800_000_600)
        let summary = record.summary
        #expect(summary.id == record.id)
        #expect(summary.bookID == "book")
        #expect(summary.chapterIndex == 4)
        #expect(summary.utf16Range == 0..<30)
        #expect(summary.fingerprint == Self.voice)
        #expect(summary.fileName == record.fileName)
        #expect(summary.state == .complete)
        let piece = summary.retentionPiece
        #expect(piece.sentences.isEmpty)
        #expect(piece.sentenceOffsets == nil)
        var expected = record.piece
        expected.sentences = []
        expected.sentenceOffsets = nil
        #expect(piece == expected)
        #expect(piece.lastUsed == Date(timeIntervalSince1970: 1_800_000_600))
        // The eviction plan is the same for the full piece and for its summary.
        let policy = BufferPolicy(settings: BufferSettings(sizeCapBytes: 10_000))
        var unpinned = record
        unpinned.piece.isPinned = false
        let full = policy.evictionPlan(pieces: [unpinned.piece], resumePositions: [:])
        let light = policy.evictionPlan(pieces: [unpinned.summary.retentionPiece], resumePositions: [:])
        #expect(full == light)
        #expect(light.all == [record.id])
    }

    /// The salvage of the planner goes into the store unchanged.
    @Test func salvageIsBuiltFromThePlannersKeptPiece() throws {
        let texts = ["第一句话在这里。", "第二句话也在这里。", "第三句话没有收到。"]
        var offset = 0
        let sentences = texts.map { text -> TTSSentence in
            defer { offset += text.utf16.count }
            return TTSSentence(sentence: Sentence(range: offset..<offset + text.utf16.count, paragraphIndex: 0), ttsText: text)
        }
        let planner = PiecePlanner(sentences: sentences, requestSize: 300)
        let piece = try #require(planner.plan(hole: 0..<3).first)
        #expect(piece.sentences.count == 3)
        let kept = try #require(planner.salvage(piece, lastConfirmedEntry: 1).kept)
        let salvage = SalvagedAudio(kept: kept, byteCount: 14_400, timing: PieceTiming(duration: 2.4))
        #expect(salvage.utf16Range == kept.utf16Range)
        #expect(salvage.sentences == Array(piece.sentences.prefix(2)))
        #expect(salvage.utf16Range.upperBound == sentences[1].sentence.range.upperBound)
    }

    @Test func audioIsEnteredOnlyAtConfidentOffsets() {
        #expect(SentenceTiming.minimumEntrySilenceSeconds == 0.120)
        #expect(StoredPiece.SentenceOffset(time: 1, confidence: 1).isEntryPoint)
        #expect(StoredPiece.SentenceOffset(time: 1, confidence: SentenceTiming.entryConfidence).isEntryPoint)
        #expect(!StoredPiece.SentenceOffset(time: 1, confidence: 0.49).isEntryPoint)
        // An interpolated boundary of `StoredPiece.resplit` has confidence 0: no entry point
        // (a stored piece may still be entered there through `PieceLayout.boundedUnits`).
        #expect(!StoredPiece.SentenceOffset(time: 1, confidence: 0).isEntryPoint)
    }

    /// design-2 §1.7: for audio made faster than 1× the entry silence is divided by the
    /// speed; at or below 1× it stays.
    @Test func theEntrySilenceFollowsTheSpeedAboveOneTimes() {
        #expect(SentenceTiming.minimumEntrySilenceSeconds(speed: 1) == 0.120)
        #expect(abs(SentenceTiming.minimumEntrySilenceSeconds(speed: 1.5) - 0.08) < 1e-12)
        #expect(abs(SentenceTiming.minimumEntrySilenceSeconds(speed: 2) - 0.06) < 1e-12)
        #expect(SentenceTiming.minimumEntrySilenceSeconds(speed: 0.5) == 0.120)
        #expect(SentenceTiming.minimumEntrySilenceSeconds(speed: .infinity) == 0.120)
        #expect(SentenceTiming.pauseDivisor(speed: 1.25) == 1.25)
    }

    @Test func savedLinkMemoryAgesByWallClockTime() {
        let saved = Date(timeIntervalSince1970: 1_800_000_000)
        let memory = SavedLinkMemory(savedAt: saved, links: [
            LinkMemory(host: "a", lossLevel: 3, gateOpensInSeconds: 300, ceiling: 150, ceilingSecondsLeft: 600, ceilingHeldSecondsLeft: 100),
            LinkMemory(host: "b", lossLevel: 1, gateOpensInSeconds: 15),
        ])
        let later = memory.aged(to: saved.addingTimeInterval(120))
        #expect(later[0] == LinkMemory(
            host: "a", lossLevel: 3, gateOpensInSeconds: 180, ceiling: 150, ceilingSecondsLeft: 480, ceilingHeldSecondsLeft: 0))
        // The gap has run out; the ladder position stays.
        #expect(later[1] == LinkMemory(host: "b", lossLevel: 1))
        // A wall clock that was set back ages nothing.
        #expect(memory.aged(to: saved.addingTimeInterval(-3_600)) == memory.links)
        let muchLater = memory.aged(to: saved.addingTimeInterval(86_400))
        #expect(muchLater[0] == LinkMemory(host: "a", lossLevel: 3))
    }

    @Test func savedLinkMemorySurvivesEncoding() throws {
        let memory = SavedLinkMemory(savedAt: Date(timeIntervalSince1970: 1_800_000_000), links: [
            LinkMemory(host: "westus.tts.speech.microsoft.com", lossLevel: 2, gateOpensInSeconds: 60, ceiling: 80, ceilingSecondsLeft: 400),
        ])
        let decoded = try JSONDecoder().decode(SavedLinkMemory.self, from: JSONEncoder().encode(memory))
        #expect(decoded == memory)
    }
}

@Suite struct ChapterRecordTests {
    static func chapters() -> [ChapterContent] {
        [
            ChapterContent(title: "", text: "呐喊\n鲁迅", isFrontMatter: true),
            ChapterContent(
                title: "第一章", text: "第一章\n这是自己写的测试文字，不是任何一本书里的。\n第二段有一个表情😀和一张图\u{FFFC}。",
                styleRuns: [.init(range: 0..<3, kind: .heading(level: 1))],
                attachments: [.init(utf16Offset: 38, resourceName: "images/a.webp", altText: "图")]),
            ChapterContent(title: "Chapter 2", text: "Plain ASCII text."),
        ]
    }

    /// The file `BookLibrary` writes: every chapter's UTF-8 bytes, back to back.
    static func textFile(bookID: String = "book") -> (file: Data, records: [ChapterRecord]) {
        var file = Data()
        var records: [ChapterRecord] = []
        for (index, content) in chapters().enumerated() {
            let record = ChapterRecord(bookID: bookID, index: index, content: content, byteOffset: file.count)
            file.append(Data(content.text.utf8))
            records.append(record)
        }
        return (file, records)
    }

    @Test func recordsDescribeBackToBackByteRanges() {
        let (file, records) = Self.textFile()
        #expect(records.first?.textByteRange.lowerBound == 0)
        #expect(records.last?.textByteRange.upperBound == file.count)
        for (earlier, later) in zip(records, records.dropFirst()) {
            #expect(earlier.textByteRange.upperBound == later.textByteRange.lowerBound)
        }
        for (record, content) in zip(records, Self.chapters()) {
            #expect(record.textByteRange.count == content.text.utf8.count)
            #expect(record.utf16Length == content.text.utf16.count)
            #expect(record.textHash == StableHash.sha256Hex(content.text))
            #expect(record.title == content.title)
            #expect(record.isFrontMatter == content.isFrontMatter)
        }
    }

    @Test func chaptersComeBackExactlyAsTheyWereConverted() throws {
        let (file, records) = Self.textFile()
        for (record, content) in zip(records, Self.chapters()) {
            #expect(try #require(record.content(inTextFile: file)) == content)
        }
        // A mapped file handed over as a slice of a larger buffer reads the same.
        let padded = Data([0xFF, 0xFE]) + file
        let slice = padded[2...]
        #expect(try #require(records[1].content(inTextFile: slice)) == Self.chapters()[1])
    }

    @Test func aFileThatNoLongerHoldsTheChapterIsRefused() {
        let (file, records) = Self.textFile()
        #expect(records[2].content(inTextFile: file.dropLast(1)) == nil)
        #expect(records[1].content(inTextFile: Data()) == nil)
        var damaged = file
        damaged[records[1].textByteRange.lowerBound + 3] ^= 0x01
        #expect(records[1].content(inTextFile: damaged) == nil)
        // The other chapters are untouched by damage elsewhere.
        #expect(records[0].content(inTextFile: damaged) != nil)
        #expect(records[2].content(inTextFile: damaged) != nil)
    }

    @Test func recordsSurviveEncoding() throws {
        let (_, records) = Self.textFile()
        let decoded = try JSONDecoder().decode([ChapterRecord].self, from: JSONEncoder().encode(records))
        #expect(decoded == records)
        let book = BookRecord(
            id: "book", metadata: BookMetadata(title: "呐喊", author: "鲁迅", language: "zh-CN"), format: .txt,
            sourceFileName: "source.txt", sourceEncoding: "gb18030",
            toc: [TOCEntry(title: "第一章", chapterIndex: 1)], chapterCount: records.count,
            importedAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try JSONDecoder().decode(BookRecord.self, from: JSONEncoder().encode(book)) == book)
    }
}
