import Foundation
import ListeningShared

/// Answers whose sentences lie where the test knows them, so that what the listener heard is
/// judged against the audio itself, not against the alignment's estimates (decision 85: an
/// estimate that runs ahead of the audio must not cost the end of a sentence).
///
/// Built from the fixture's own frames. A sentence is speech: the fixture's first 6.48 s,
/// from its first frame on (Azure's 0.13 s lead silence, then speech with no pause over
/// 0.11 s; the first frame needs no bytes of the frames before it, so every sentence decodes
/// on its own, and a longer one starts the speech over). At each comma the speech stops for
/// a short pause (0.1-0.25 s, and the lead silence of the speech that follows), as Azure's
/// does. Then digital silence for its pause: the fixture's last frame, which carries no
/// audio. Its pace and its pauses follow from its text, so a sentence sounds the same in
/// every answer at one speed. Paces stray from the planning figure (0.2 s per character) by
/// up to a quarter, and a quarter of the pauses are too short for the alignment to be sure
/// of an end while a piece arrives: its estimates can run ahead of the audio, into the
/// speech of the sentence before.
enum TruthAudio {
    /// Where a sentence lies in its answer, in seconds from the answer's start.
    struct Sentence: Sendable, Equatable {
        var position: SentencePosition
        var start: TimeInterval
        /// The end of its speech; its pause runs to `end`, the next sentence's start.
        var speechEnd: TimeInterval
        var end: TimeInterval
    }

    typealias Spoken = (position: SentencePosition, text: String)

    static let frameBytes = 144
    static let frameSeconds = 0.024
    /// The fixture's speech before its first sentence pause.
    static let speechFrames = 270
    static let silentFrame = 673
    /// The pauses after a sentence at 1x, before the next sentence's 0.13 s lead.
    static let pauses: [TimeInterval] = [0.3, 0.5, 0.65, 0.8]
    /// The pauses at a comma at 1x, before the 0.13 s lead of the speech after it.
    static let commaPauses: [TimeInterval] = [0.1, 0.15, 0.2, 0.25]
    static let commas: Set<Character> = ["，", "、", "；", "：", ",", ";", ":"]

    private static func frame(_ index: Int) -> Data {
        AzureAudio.mp3.subdata(in: index * frameBytes..<(index + 1) * frameBytes)
    }

    private static let speech = (0..<speechFrames).map(frame)
    private static let silence = frame(silentFrame)

    /// A hash of `text` that is the same in every run (FNV-1a over its UTF-8).
    static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return hash
    }

    /// The answer that speaks `sentences` in order at `speed`, and where each lies in it.
    static func answer(_ sentences: [Spoken], speed: Double) -> (audio: Data, sentences: [Sentence]) {
        let speed = speed.isFinite && speed > 0 ? speed : 1
        var audio = Data()
        var frames = 0
        var truth: [Sentence] = []
        let frameCount = { (seconds: TimeInterval) in Int((seconds / speed / frameSeconds).rounded()) }
        for sentence in sentences {
            let hash = stableHash(sentence.text)
            let pace = 0.75 + Double(hash % 51) / 100
            let pause = pauses[Int((hash >> 8) % UInt64(pauses.count))]
            let commaPause = commaPauses[Int((hash >> 16) % UInt64(commaPauses.count))]
            let parts = sentence.text.split(omittingEmptySubsequences: true) { commas.contains($0) }
            let start = Double(frames) * frameSeconds
            for (index, part) in parts.enumerated() {
                if index > 0 {
                    let count = max(1, frameCount(commaPause))
                    for _ in 0..<count { audio.append(silence) }
                    frames += count
                }
                let count = max(10, frameCount(Double(part.count + 1) * 0.2 * pace))
                for frame in 0..<count { audio.append(speech[frame % speechFrames]) }
                frames += count
            }
            if parts.isEmpty {
                for frame in 0..<10 { audio.append(speech[frame]) }
                frames += 10
            }
            let speechEnd = Double(frames) * frameSeconds
            let pauseCount = max(1, frameCount(pause))
            for _ in 0..<pauseCount { audio.append(silence) }
            frames += pauseCount
            truth.append(Sentence(position: sentence.position, start: start, speechEnd: speechEnd, end: Double(frames) * frameSeconds))
        }
        return (audio, truth)
    }

    /// The sentences of `book` (its spoken sentences in order, with their texts) that a
    /// request's `text` speaks, in order; nil when it speaks something else.
    static func sentences(of text: String, in book: [Spoken]) -> [Spoken]? {
        candidates: for first in book.indices where text.hasPrefix(book[first].text) {
            var rest = Substring(text)
            var index = first
            var found: [Spoken] = []
            while true {
                rest = rest.drop { $0 == " " || $0 == "\n" }
                if rest.isEmpty { return found }
                guard index < book.count, rest.hasPrefix(book[index].text) else { continue candidates }
                found.append(book[index])
                rest = rest.dropFirst(book[index].text.count)
                index += 1
            }
        }
        return nil
    }
}
