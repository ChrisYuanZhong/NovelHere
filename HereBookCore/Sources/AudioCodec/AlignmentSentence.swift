import CoreModel
import Foundation
import TTSPlanning

/// What the aligner needs to know about one spoken sentence of a piece: how long it is and
/// how it ends. No text.
///
/// Made by `Listening` for the sentences of the piece it sent, in audio order, one per
/// entry of `PlannedPiece.sentences`.
public struct AlignmentSentence: Sendable, Hashable {
    /// Characters of the sentence's TTS text; the share of the piece's speaking time the
    /// sentence is expected to take.
    public var characterCount: Int
    /// The next spoken sentence starts a new paragraph (false for the last sentence of
    /// the piece).
    public var endsParagraph: Bool
    /// The sentence ends with 。！？… or their ASCII forms, closing quotes aside. One that
    /// does not was cut by length or ends with a comma, colon or dash, and the voice makes
    /// a short pause after it or none.
    public var endsWithSentenceFinalPunctuation: Bool

    /// Sentence-final punctuation inside the sentence, with more text after it: the
    /// splitter keeps a short sentence with its neighbour (`阿！这不是……？`, `“……。”母亲说。`),
    /// and the voice makes its long pause there all the same.
    public var innerPauseCount: Int

    public init(
        characterCount: Int, endsParagraph: Bool = false, endsWithSentenceFinalPunctuation: Bool = true,
        innerPauseCount: Int = 0
    ) {
        self.characterCount = max(characterCount, 1)
        self.endsParagraph = endsParagraph
        self.endsWithSentenceFinalPunctuation = endsWithSentenceFinalPunctuation
        self.innerPauseCount = max(innerPauseCount, 0)
    }

    /// From the text that was sent for the sentence.
    public init(ttsText: String, endsParagraph: Bool = false) {
        let marks = Self.sentenceEnds(in: ttsText)
        self.init(
            characterCount: ttsText.count, endsParagraph: endsParagraph,
            endsWithSentenceFinalPunctuation: marks.atEnd, innerPauseCount: marks.inside)
    }

    /// The spoken sentences of `piece`, which was planned from `sentences` (the chapter's
    /// list): one per entry of `piece.sentences`, in the same order.
    public static func spoken(in piece: PlannedPiece, of sentences: [TTSSentence]) -> [AlignmentSentence] {
        let spoken = piece.sentenceRange.clamped(to: 0..<sentences.count).map { sentences[$0] }.filter { !$0.isSkipped }
        return spoken.enumerated().map { index, sentence in
            let next = index + 1 < spoken.count ? spoken[index + 1] : nil
            return AlignmentSentence(
                ttsText: sentence.ttsText,
                endsParagraph: next.map { $0.sentence.paragraphIndex != sentence.sentence.paragraphIndex } ?? false)
        }
    }

    /// A voice makes its long pause here.
    var expectsLongPause: Bool { endsParagraph || endsWithSentenceFinalPunctuation }

    private static let terminators: Set<Character> = ["。", "！", "？", "!", "?", ".", "…", "‥", "．", "｡"]
    private static let closers: Set<Character> = [
        "”", "’", "\"", "'", "」", "』", "）", ")", "】", "》", "〉", "]", "］", "〕", "»",
    ]

    /// Runs of sentence-final punctuation in `text`: how many have text after them, and
    /// whether the text ends with one (closing quotes and spaces aside). An ASCII full
    /// stop inside a word or number (`3.14`, `U.S.A`) is not one.
    private static func sentenceEnds(in text: String) -> (inside: Int, atEnd: Bool) {
        let characters = Array(text)
        var inside = 0
        var index = 0
        while index < characters.count {
            guard terminators.contains(characters[index]) else {
                index += 1
                continue
            }
            let isASCIIStop = characters[index] == "."
            var next = index + 1
            while next < characters.count, terminators.contains(characters[next]) { next += 1 }
            let isGlued = isASCIIStop && next == index + 1 && next < characters.count
                && (characters[next].isLetter || characters[next].isNumber)
            while next < characters.count, closers.contains(characters[next]) || characters[next].isWhitespace { next += 1 }
            if next == characters.count { return (inside, true) }
            if !isGlued { inside += 1 }
            index = next
        }
        return (inside, false)
    }
}
