import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import Storage

/// design-2 §1.3 and §15 ("first"): every field of a voice fingerprint survives the
/// database. `audioPiece` keeps a fingerprint as six columns, and a relaunch rebuilds it
/// from them alone; a field the columns don't return would be lost, and stored audio would
/// stop covering the voice that made it. The speaking language is therefore folded into
/// `style` (`;lang=zh-CN`), as style degree and role are.
@Suite struct FingerprintStorageTests {
    /// Every field set: the style holding style, degree, role and speaking language; a
    /// pitch; a format; the rate the server bakes in.
    static let full = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural",
        style: "chat;degree=1.5;role=YoungAdultFemale;lang=zh-CN", pitch: "+2st",
        outputFormat: "audio-24khz-96kbitrate-mono-mp3", serverRate: "1.35")
    /// The same voice with Speaking Language "Automatic".
    static let automatic = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural",
        style: "chat;degree=1.5;role=YoungAdultFemale", pitch: "+2st",
        outputFormat: "audio-24khz-96kbitrate-mono-mp3", serverRate: "1.35")

    /// The stored properties of `VoiceFingerprint` this test knows the columns for. A new
    /// property fails the test until it has a column, or is folded into one.
    static let knownProperties: Set<String> = ["serviceFamily", "voice", "style", "pitch", "outputFormat", "serverRate"]

    @Test func everyFieldOfTheFingerprintIsAPropertyTheColumnsKnow() {
        let properties = Mirror(reflecting: Self.full).children.compactMap(\.label)
        #expect(Set(properties) == Self.knownProperties, "VoiceFingerprint gained or lost a stored property")
        // Every one of them is set in the sample, so the round trip below exercises it.
        for child in Mirror(reflecting: Self.full).children {
            let value = child.value
            let isNil = Mirror(reflecting: value).displayStyle == .optional && Mirror(reflecting: value).children.isEmpty
            #expect(!isNil, "\(child.label ?? "?") is not set in the sample")
        }
    }

    /// Written, the database closed, opened again (a relaunch): the summary and the record
    /// give back an equal fingerprint, property by property, with the same stable string.
    @Test func aFingerprintWithEveryFieldRoundTripsThroughAReopenedDatabase() throws {
        let directory = try TemporaryDirectory()
        let piece = Sample.piece(state: .complete, voice: Self.full)
        do {
            let database = try directory.open()
            let sample = Sample.book()
            try database.books.insert(sample.book, chapters: sample.chapters)
            try database.audioPieces.insert(piece)
        }
        let reopened = try directory.open()
        let summary = try #require(try reopened.audioPieces.summaries(bookID: "book-1").first)
        let record = try #require(try reopened.audioPieces.record(id: piece.id))
        for read in [summary.fingerprint, record.piece.fingerprint] {
            #expect(read == Self.full)
            #expect(read.stableString == Self.full.stableString)
            #expect(read.stableString.contains("rate=1.35"))
            #expect(read.style?.hasSuffix(";lang=zh-CN") == true)
            #expect(read.stableString != Self.automatic.stableString)
            let original = Dictionary(uniqueKeysWithValues: Mirror(reflecting: Self.full).children.map {
                ($0.label ?? "", String(describing: $0.value))
            })
            for child in Mirror(reflecting: read).children {
                #expect(String(describing: child.value) == original[child.label ?? ""], "\(child.label ?? "?")")
            }
        }
        // The style is one column, with the language in it.
        #expect(try reopened.strings("SELECT voiceStyle FROM audioPiece") == [Self.full.style])
        #expect(try reopened.strings("SELECT voiceRate FROM audioPiece") == ["1.35"])
        // The filtered read a download uses finds it by the same fingerprint.
        #expect(try reopened.audioPieces.summaries(bookID: "book-1", fingerprints: [Self.full]).map(\.id) == [piece.id])
        #expect(try reopened.audioPieces.summaries(bookID: "book-1", fingerprints: [Self.automatic]).isEmpty)
    }

    /// After the relaunch, audio made with Speaking Language zh-CN covers the zh-CN
    /// voice's sentences and not the Automatic one's.
    @Test func theSpeakingLanguageKeepsItsAudioApartAfterAReopen() throws {
        let directory = try TemporaryDirectory()
        let piece = Sample.piece(state: .complete, voice: Self.full)
        do {
            let database = try directory.open()
            let sample = Sample.book()
            try database.books.insert(sample.book, chapters: sample.chapters)
            try database.audioPieces.insert(piece)
        }
        let reopened = try directory.open()
        let pieces = try reopened.audioPieces.records(bookID: "book-1", chapterIndex: 0).map(\.piece)
        let sentences = [
            TTSSentence(sentence: Sentence(range: 0..<11, paragraphIndex: 1), ttsText: "雨停了，山路上没有人。"),
            TTSSentence(sentence: Sentence(range: 12..<24, paragraphIndex: 2), ttsText: "他把灯点亮，又走了一段。"),
        ]
        let zh = CoverageMap(chapterIndex: 0, fingerprint: Self.full, sentences: sentences, pieces: pieces)
        let auto = CoverageMap(chapterIndex: 0, fingerprint: Self.automatic, sentences: sentences, pieces: pieces)
        #expect(zh.isCovered(0))
        #expect(zh.isCovered(1))
        #expect(!auto.isCovered(0))
        #expect(!auto.isCovered(1))
    }

    /// At 1× nothing is sent and nothing is stored for the rate: the fingerprint is
    /// today's, byte for byte, and audio stored before speed was a synthesis setting stays
    /// valid.
    @Test func atNormalSpeedTheRateColumnIsEmpty() throws {
        let (database, _) = try makeDatabase()
        let sample = Sample.book()
        try database.books.insert(sample.book, chapters: sample.chapters)
        let normal = VoiceFingerprint(
            serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")
        try database.audioPieces.insert(Sample.piece(state: .complete, voice: normal))
        #expect(try database.strings("SELECT voiceRate FROM audioPiece") == [nil])
        #expect(try database.audioPieces.summaries(bookID: "book-1").first?.fingerprint.stableString == normal.stableString)
        #expect(!normal.stableString.contains("rate="))
    }
}
