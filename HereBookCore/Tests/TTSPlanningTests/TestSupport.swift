import CoreModel
import Foundation
@testable import TTSPlanning

/// Seeded generator so randomized tests are reproducible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

let testVoice = VoiceFingerprint(
    serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3"
)
let otherVoice = VoiceFingerprint(
    serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3"
)
let testDate = Date(timeIntervalSince1970: 1_800_000_000)

/// Web-novel-like text: short paragraphs of Chinese sentences, with junk lines that the
/// built-in rules skip.
func randomChapterText(paragraphs: Int, using rng: inout SplitMix64) -> String {
    let alphabet = Array("天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏的一是了我不人在他有这个上们来到时大")
    let terminators = ["。", "！", "？", "……", "。”"]
    let junk = ["（本章完）", "求月票！求推荐票！", "……", "www.xxx.com 最快更新", "＊＊＊"]
    var lines: [String] = []
    for _ in 0..<paragraphs {
        if Int.random(in: 0..<8, using: &rng) == 0 {
            lines.append(junk.randomElement(using: &rng)!)
            continue
        }
        var line = ""
        for _ in 0..<Int.random(in: 1...5, using: &rng) {
            let length = Int.random(in: 2...60, using: &rng)
            for position in 0..<length {
                line.append(alphabet.randomElement(using: &rng)!)
                if position % 13 == 12, position + 1 < length { line.append("，") }
            }
            line += terminators.randomElement(using: &rng)!
        }
        lines.append(line)
    }
    return TextNormalizer.normalize(paragraphs: lines)
}

func ttsSentences(
    for text: String,
    splitter: SentenceSplitter = SentenceSplitter(),
    pipeline: TTSTextPipeline = TTSTextPipeline()
) -> [TTSSentence] {
    pipeline.prepare(splitter.sentences(in: text), in: text)
}

/// Hand-made sentences: `lengths[i]` is both the UTF-16 length and the character count of
/// sentence i; `paragraphs[i]` its paragraph (default: all in paragraph 0).
func syntheticSentences(
    _ lengths: [Int], paragraphs: [Int]? = nil, skipped: Set<Int> = []
) -> [TTSSentence] {
    var result: [TTSSentence] = []
    var offset = 0
    var previousParagraph = paragraphs?.first ?? 0
    for (index, length) in lengths.enumerated() {
        let paragraph = paragraphs?[index] ?? 0
        if paragraph != previousParagraph { offset += 1 }   // the "\n"
        previousParagraph = paragraph
        let sentence = Sentence(range: offset..<offset + length, paragraphIndex: paragraph)
        result.append(TTSSentence(
            sentence: sentence,
            ttsText: skipped.contains(index) ? "" : "句\(index)。",
            characterCount: length
        ))
        offset += length
    }
    return result
}

/// The stored piece a successful request for `planned` would leave behind.
func stored(
    _ planned: PlannedPiece,
    bookID: String = "book",
    chapter: Int = 0,
    voice: VoiceFingerprint = testVoice,
    secondsPerCharacter: Double = 0.2
) -> StoredPiece {
    StoredPiece(
        bookID: bookID,
        chapterIndex: chapter,
        utf16Range: planned.utf16Range,
        sentences: planned.sentences,
        fingerprint: voice,
        duration: Double(planned.characterCount) * secondsPerCharacter,
        byteCount: planned.characterCount * 1290,
        createdAt: testDate
    )
}

func spokenIndices(_ sentences: [TTSSentence], in range: Range<Int>) -> [Int] {
    range.filter { !sentences[$0].isSkipped }
}

// MARK: - Listening simulation

/// "2 per character plus about 40 markup per request" (PLAN 6.7): what a piece of Chinese
/// text counts against the quota.
func countedCharacters(_ piece: PlannedPiece) -> Int { 2 * piece.characterCount + 40 }

/// Chinese-novel-like sentence lengths (6...45 characters) in paragraphs of 1...4 sentences.
func novelSentences(count: Int, seed: UInt64, lengths range: ClosedRange<Int> = 6...45) -> [TTSSentence] {
    var rng = SplitMix64(seed: seed)
    var lengths: [Int] = []
    var paragraphs: [Int] = []
    var paragraph = 0
    while lengths.count < count {
        for _ in 0..<Int.random(in: 1...4, using: &rng) where lengths.count < count {
            lengths.append(Int.random(in: range, using: &rng))
            paragraphs.append(paragraph)
        }
        paragraph += 1
    }
    return syntheticSentences(lengths, paragraphs: paragraphs)
}

/// A scripted listener and a scripted provider around `AheadPlanner` and `SeekDebouncer`,
/// stepped with a fixed clock. Deterministic.
///
/// - A request of n characters is complete `latency.expectedFinish(n)` after it was sent and
///   returns `audio.expectedDuration(n)` seconds of audio. Audio is playable only once the
///   whole response is there (worse than the app, which plays a response while it arrives).
/// - Request starts are at least `minimumSpacing` apart (PLAN 6.5).
/// - Playback starts as soon as the target sentence is stored and stops when stored audio
///   runs out (an underrun).
struct ListeningSimulation {
    struct Start {
        var time: TimeInterval
        var piece: PlannedPiece
        var priority: PlanningPriority
    }

    let sentences: [TTSSentence]
    let planner: AheadPlanner
    let latency: LatencyModel
    let audio: AudioLengthModel
    var caps = PlanningCaps.none
    var minimumSpacing: TimeInterval = 1
    var step: TimeInterval = 0.05

    private var ticks = 0
    var now: TimeInterval { Double(ticks) * step }
    private(set) var pieces: [StoredPiece] = []
    private(set) var coverage: CoverageMap
    private(set) var flights: [(piece: PlannedPiece, priority: PlanningPriority, finish: TimeInterval)] = []
    private(set) var debouncer = SeekDebouncer<Int>()
    private(set) var playhead = 0
    private(set) var playedAudio: TimeInterval = 0
    private(set) var isPlaying = false
    /// Listening seconds played since the last seek.
    private(set) var stayed: TimeInterval = 0

    private(set) var starts: [Start] = []
    /// Lowest stored audio ahead (listening seconds) seen while playing since the last seek.
    private(set) var minimumBuffer = TimeInterval.infinity
    private(set) var underruns = 0
    private(set) var playbackStartedAt: TimeInterval?

    init(sentences: [TTSSentence], planner: AheadPlanner, latency: LatencyModel = .seed, audio: AudioLengthModel = .seed) {
        self.sentences = sentences
        self.planner = planner
        self.latency = latency
        self.audio = audio
        coverage = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: [])
    }

    var countedCharacters: Int { starts.reduce(0) { $0 + TTSPlanningTests.countedCharacters($1.piece) } }

    var demand: AheadPlanner.Demand {
        AheadPlanner.Demand(
            playheadSentence: playhead,
            playheadAudioOffset: playedAudio,
            stayedSeconds: stayed,
            inFlight: flights.map(\.piece.sentenceRange),
            playbackRequestsInFlight: flights.filter { $0.priority != .download }.count,
            downloadRequestsInFlight: flights.filter { $0.priority == .download }.count,
            isAudioPlaying: isPlaying
        )
    }

    var storedAheadSeconds: TimeInterval { planner.levels(coverage: coverage, demand: demand).storedAheadSeconds }

    /// The most request starts in any 60 s window.
    var mostStartsPerMinute: Int {
        starts.indices.map { first in starts[first...].prefix { $0.time - starts[first].time < 60 }.count }.max() ?? 0
    }

    mutating func seek(to sentence: Int) {
        playhead = sentence
        playedAudio = 0
        isPlaying = false
        stayed = 0
        minimumBuffer = .infinity
        playbackStartedAt = nil
        debouncer.seek(to: sentence, at: now)
    }

    mutating func run(until end: TimeInterval) {
        while Double(ticks + 1) * step <= end + 1e-9 {
            ticks += 1
            deliver()
            play()
            plan()
            if isPlaying { minimumBuffer = min(minimumBuffer, storedAheadSeconds) }
        }
    }

    private mutating func deliver() {
        let deadline = now + 1e-9
        let arrived = flights.filter { $0.finish <= deadline }
        guard !arrived.isEmpty else { return }
        flights.removeAll { $0.finish <= deadline }
        for flight in arrived {
            pieces.append(StoredPiece(
                bookID: "book", chapterIndex: 0, utf16Range: flight.piece.utf16Range, sentences: flight.piece.sentences,
                fingerprint: testVoice, duration: audio.expectedDuration(characters: flight.piece.characterCount),
                byteCount: flight.piece.characterCount * 1200, createdAt: testDate))
        }
        coverage = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
    }

    private mutating func play() {
        if !isPlaying {
            guard playhead < sentences.count, coverage.duration(ofSentence: playhead) != nil else { return }
            isPlaying = true
            if playbackStartedAt == nil { playbackStartedAt = now }
            return
        }
        // The audio is made at the speed (design-2 §1.7): it plays at 1x.
        var budget = step
        while budget > 1e-12 {
            guard playhead < sentences.count, let duration = coverage.duration(ofSentence: playhead) else {
                isPlaying = false
                if playhead < sentences.count { underruns += 1 }
                return
            }
            let left = duration - playedAudio
            if left > budget {
                playedAudio += budget
                budget = 0
            } else {
                budget -= left
                playhead += 1
                playedAudio = 0
            }
        }
        stayed += step
    }

    private mutating func plan() {
        guard debouncer.mayRequest(now: now + 1e-9) else { return }
        if let last = starts.last, now - last.time < minimumSpacing - 1e-9 { return }
        guard case .request(let piece, let priority) = planner.next(coverage: coverage, demand: demand, caps: caps) else { return }
        _ = debouncer.start(now: now + 1e-9)
        flights.append((piece, priority, now + latency.expectedFinish(characters: piece.characterCount)))
        starts.append(Start(time: now, piece: piece, priority: priority))
    }
}
