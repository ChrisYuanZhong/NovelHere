import CoreModel
import EPUBImport
import Foundation
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
import TXTImport

/// What one module hands to the next: book -> sentences -> TTS text -> pieces -> request.
@Suite struct PipelineContractTests {
    static let config = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural", maxRequestCharacters: 700)
    /// Not a real key; no request built here is ever sent.
    static let placeholderSecret = "not-a-real-key"

    static func prepared(_ text: String) -> [TTSSentence] {
        TTSTextPipeline().prepare(SentenceSplitter().sentences(in: text), in: text)
    }

    /// Fails unless the request builder accepts `piece` and bills something for it.
    static func expectSendable(_ piece: PlannedPiece, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!piece.sentences.isEmpty, sourceLocation: sourceLocation)
        #expect(throws: Never.self, sourceLocation: sourceLocation) {
            let request = try AzureRequestBuilder.makeRequest(text: piece.ttsText, config: config, secret: placeholderSecret)
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(body.contains(SSMLBuilder.escape(piece.ttsText)), sourceLocation: sourceLocation)
        }
        #expect(BillableCounter.count(text: piece.ttsText, config: config) >= piece.characterCount, sourceLocation: sourceLocation)
    }

    // MARK: - "Has something to speak" is one definition

    /// Whatever the text rules keep, the provider must be willing to send: checked for every
    /// Unicode scalar on its own.
    @Test func everyScalarTheRulesKeepIsSendable() {
        var kept = 0
        // Planes 0 and 1 in full; a sample of the rest (ideographs, unassigned, private use).
        let values = [Array(UInt32(0)...0x1FFFF), Array(stride(from: UInt32(0x20000), through: 0x10FFFF, by: 61))].joined()
        for value in values {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let text = String(scalar)
            let ttsText = TTSTextPipeline.builtInTTSText(for: text)
            guard !ttsText.isEmpty else { continue }
            kept += 1
            if !SSMLBuilder.hasSpeakableContent(ttsText) || SSMLBuilder.escape(ttsText).isEmpty {
                Issue.record("U+\(String(value, radix: 16)) is kept by the text rules but not sendable")
            }
        }
        #expect(kept > 50_000)   // the BMP ideographs and hangul at least
    }

    /// Sentences of symbols, radicals or enclosed characters only that the rules keep: the
    /// request builder accepts each one as a piece of its own.
    @Test(arguments: ["㈠", "℃", "⼈", "㎡", "№", "䷀", "ª", "½", "Ⅳ", "(a)", "第一章", "A"])
    func loneKeptSentenceIsSendable(text: String) {
        let sentence = TTSSentence(sentence: Sentence(range: 0..<text.utf16.count, paragraphIndex: 0),
                                   ttsText: TTSTextPipeline().ttsText(for: text))
        #expect(!sentence.isSkipped)
        let pieces = PiecePlanner(sentences: [sentence]).plan(hole: 0..<1)
        #expect(pieces.count == 1)
        pieces.forEach { Self.expectSendable($0) }
    }

    /// And what the rules skip for having nothing to say is never planned, and would be
    /// refused if it were sent.
    @Test(arguments: ["……", "※※※※", "😀😀", "\u{FFFE}", "\u{FFFC}", "ʰ", "❶", " \u{3000}"])
    func loneSkippedSentenceIsNeverPlanned(text: String) {
        let sentence = TTSSentence(sentence: Sentence(range: 0..<text.utf16.count, paragraphIndex: 0),
                                   ttsText: TTSTextPipeline().ttsText(for: text))
        #expect(sentence.isSkipped)
        #expect(PiecePlanner(sentences: [sentence]).plan(hole: 0..<1).isEmpty)
        #expect(throws: AzureRequestError.noSpeakableContent) {
            try AzureRequestBuilder.makeRequest(text: text, config: Self.config, secret: Self.placeholderSecret)
        }
    }

    /// A user rule may leave a sentence with nothing to say; it must then be skipped, not sent.
    @Test func userRuleCannotProduceAnUnsendablePiece() {
        let pipeline = TTSTextPipeline(rules: [
            ReplacementRule(pattern: "删除", replacement: "——"),
            ReplacementRule(pattern: "符号", replacement: "<&>"),
        ])
        #expect(pipeline.ttsText(for: "删除。") == "")
        let text = "符号在这里。"
        let sentences = pipeline.prepare(SentenceSplitter().sentences(in: text), in: text)
        let pieces = PiecePlanner(sentences: sentences).plan(hole: 0..<sentences.count)
        #expect(pieces.count == 1)
        pieces.forEach { Self.expectSendable($0) }
    }

    // MARK: - TXT file to requests

    @Test func txtBookFlowsThroughToRequestsAndCoverage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nh-integration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let paragraph = "他推开门，看见院子里的槐树又落了一地的花。“你回来了？”母亲问。AT&T 的账单 <还没付>，温度是 25℃。\n"
        var source = "楔子\n\n很久以前。\n\n"
        for chapter in 1...3 {
            source += "第\(chapter)章 归乡\n\n" + String(repeating: paragraph, count: 30)
            source += "㈠\n\n※※※※※※\n\n请记住本站网址 www.example.com\n\n（本章完）\n\n"
        }
        let url = directory.appendingPathComponent("book.txt")
        try Data(source.utf8).write(to: url)

        let book = try TXTBook(url: url)
        #expect(book.chapterCount == 4)

        let fingerprint = Self.config.fingerprint
        let limiterClock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(
            configuration: RateLimiterConfiguration(requestsPerMinute: Self.config.limits.requestsPerMinute),
            clock: limiterClock)
        let ledger = UsageLedger(keyFingerprint: "integration", store: InMemoryUsageStore())
        var grantTimes: [TimeInterval] = []
        var billed = 0

        for chapterIndex in 0..<book.chapterCount {
            let chapter = try book.chapter(at: chapterIndex)
            #expect(TextNormalizer.isNormalized(chapter.text))
            let sentences = Self.prepared(chapter.text)
            #expect(sentences.contains { !$0.isSkipped })

            let empty = CoverageMap(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: [])
            let planner = PiecePlanner(sentences: sentences, requestSize: Self.config.maxRequestCharacters)
            var stored: [StoredPiece] = []
            for hole in empty.holes(in: 0..<sentences.count) {
                for piece in planner.plan(hole: hole) {
                    Self.expectSendable(piece)
                    #expect(piece.characterCount <= Self.config.maxRequestCharacters || piece.sentences.count == 1)
                    #expect(!piece.ttsText.contains("example.com"))
                    #expect(!piece.ttsText.contains("本章完"))

                    // One limiter slot and one ledger reservation per request.
                    var result = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0)
                    while case .retry(let time) = result {
                        limiterClock.advance(by: time - limiterClock.now())
                        result = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0)
                    }
                    guard case .granted(let ticket) = result else {
                        Issue.record("no slot granted")
                        continue
                    }
                    grantTimes.append(ticket.startedAt)
                    let billable = BillableCounter.count(text: piece.ttsText, config: Self.config)
                    let reservation = await ledger.reserve(billable: billable)
                    #expect(await ledger.commit(reservation))
                    limiter.completed(ticket)
                    billed += billable

                    stored.append(StoredPiece(
                        bookID: "book", chapterIndex: chapterIndex, utf16Range: piece.utf16Range,
                        sentences: piece.sentences, fingerprint: fingerprint,
                        duration: Double(piece.characterCount) * BufferPolicy.defaultSecondsPerCharacter,
                        byteCount: piece.characterCount * 1290, createdAt: Date(timeIntervalSince1970: 0)))
                }
            }

            // Stored audio covers the chapter, whatever request size is asked for next, and
            // another voice sees none of it.
            let covered = CoverageMap(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences, pieces: stored)
            #expect(covered.holes(in: 0..<sentences.count).isEmpty)
            #expect(covered.orphanedPieceIDs.isEmpty)
            var otherConfig = Self.config
            otherConfig.voice = "zh-CN-YunxiNeural"
            let otherVoice = otherConfig.fingerprint
            let other = CoverageMap(chapterIndex: chapterIndex, fingerprint: otherVoice, sentences: sentences, pieces: stored)
            #expect(other.holes(in: 0..<sentences.count) == empty.holes(in: 0..<sentences.count))
        }

        #expect(await ledger.totals().committed == billed)
        #expect(billed > 0)
        // No more than 18 starts in any rolling 60 s.
        for (index, time) in grantTimes.enumerated() {
            #expect(grantTimes[index...].prefix { $0 < time + 60 }.count <= 18)
        }
    }

    // MARK: - The owner's test book, when it is on this machine

    static var realBookIsAvailable: Bool { LocalTestBook.isAvailable }

    /// Every piece planned for every chapter of the real book is accepted by the request builder.
    @Test(.enabled(if: PipelineContractTests.realBookIsAvailable))
    func realBookPlansOnlySendablePieces() throws {
        let book = try EPUBBook(url: LocalTestBook.url)
        var pieceCount = 0
        var characters = 0
        var billable = 0
        var oversized = 0
        for chapterIndex in 0..<book.chapterCount {
            let chapter = try book.chapter(at: chapterIndex)
            let sentences = Self.prepared(chapter.text)
            let planner = PiecePlanner(sentences: sentences, requestSize: Self.config.maxRequestCharacters)
            for piece in planner.plan(hole: 0..<sentences.count) {
                pieceCount += 1
                characters += piece.characterCount
                if piece.characterCount > Self.config.maxRequestCharacters { oversized += 1 }
                guard SSMLBuilder.hasSpeakableContent(piece.ttsText),
                      (try? AzureRequestBuilder.makeRequest(text: piece.ttsText, config: Self.config, secret: Self.placeholderSecret)) != nil
                else {
                    Issue.record("chapter \(chapterIndex): a planned piece was refused by the request builder")
                    continue
                }
                billable += BillableCounter.count(text: piece.ttsText, config: Self.config)
            }
        }
        #expect(oversized == 0)
        #expect(pieceCount > 3000)
        #expect(characters > 2_000_000)
        // Chinese text: about one counted character per character (decision 98).
        #expect(Double(billable) / Double(characters) > 0.95)
        #expect(Double(billable) / Double(characters) < 1.15)
        print("real book: \(pieceCount) pieces of up to \(Self.config.maxRequestCharacters), \(characters) characters, \(billable) counted")
    }
}
