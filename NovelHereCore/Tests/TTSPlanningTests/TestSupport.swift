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

/// A chapter under text replacements (decision 121): the shown chapter of `text` and its
/// sentences, each with its range in the stored text.
func shownSentences(
    for text: String, rules: [ReplacementRule], bookID: String? = nil
) -> (chapter: ShownChapter, sentences: [TTSSentence]) {
    let chapter = TextReplacer(rules: rules, bookID: bookID).apply(to: ChapterContent(title: "", text: text)).chapter
    let shown = chapter.content.text
    let sentences = TTSTextPipeline(rules: rules, bookID: bookID)
        .prepare(SentenceSplitter().sentences(in: shown), in: shown, offsets: chapter.offsets)
    return (chapter, sentences)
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
    secondsPerCharacter: Double = 0.2,
    padding: TimeInterval = 0
) -> StoredPiece {
    StoredPiece(
        bookID: bookID,
        chapterIndex: chapter,
        utf16Range: planned.utf16Range,
        sentences: planned.sentences,
        fingerprint: voice,
        duration: Double(planned.characterCount) * secondsPerCharacter + padding,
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
///   returns `audio.expectedDuration(n)` seconds of audio. Without `firstByte` its audio is
///   playable only once the whole response is there (worse than the app, which plays a
///   response while it arrives); with it, from its first byte on (the app's streaming:
///   Azure delivers far faster than playback, so the listener never catches up with the
///   arrival edge). The planner sees it in flight until it is whole either way.
/// - Request starts are at least `minimumSpacing` apart (PLAN 6.5).
/// - Playback starts as soon as the target sentence is playable and stops when playable
///   audio runs out (an underrun).
/// - `press(at:)`, `jump(to:)` and `retune(planner:audio:)` set the coordinator's ladder
///   (design-2 §2.2, decision 85); `seek(to:)` alone sets none.
struct ListeningSimulation {
    struct Start {
        var time: TimeInterval
        var piece: PlannedPiece
        var priority: PlanningPriority
    }

    let sentences: [TTSSentence]
    private(set) var planner: AheadPlanner
    let latency: LatencyModel
    private(set) var audio: AudioLengthModel
    var caps = PlanningCaps.none
    var minimumSpacing: TimeInterval = 1
    var step: TimeInterval = 0.05
    /// Seconds from sending a request to its first audio byte, when responses stream.
    var firstByte: TimeInterval?
    /// The ladder in force, sent with every demand.
    private(set) var ladder: AheadPlanner.Ladder?
    /// A Play or a retune: not debounced, only the budget of seek starts holds it (F1).
    private var bypassesDebounce = false

    private var ticks = 0
    var now: TimeInterval { Double(ticks) * step }
    private(set) var pieces: [StoredPiece] = []
    private(set) var coverage: CoverageMap
    private(set) var flights: [(piece: PlannedPiece, priority: PlanningPriority, firstByte: TimeInterval, finish: TimeInterval)] = []
    /// Stored pieces plus the pieces whose first byte has arrived: what can be played.
    private(set) var playable: CoverageMap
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
        playable = coverage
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
            isAudioPlaying: isPlaying,
            ladder: ladder
        )
    }

    var storedAheadSeconds: TimeInterval { planner.levels(coverage: coverage, demand: demand).storedAheadSeconds }

    /// Playable audio ahead of the playhead (stored or arriving), in listening seconds.
    var playableAheadSeconds: TimeInterval {
        var plain = demand
        plain.inFlight = []
        return planner.levels(coverage: playable, demand: plain).storedAheadSeconds
    }

    /// The most request starts in any 60 s window.
    var mostStartsPerMinute: Int {
        starts.indices.map { first in starts[first...].prefix { $0.time - starts[first].time < 60 }.count }.max() ?? 0
    }

    mutating func seek(to sentence: Int) {
        restart(at: sentence)
        debouncer.seek(to: sentence, at: now)
        bypassesDebounce = false
    }

    /// Play at `sentence`: not debounced (design-2 §2.6 F1), the start ladder.
    mutating func press(at sentence: Int) {
        restart(at: sentence)
        debouncer.seek(to: sentence, at: now)
        bypassesDebounce = true
        ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: sentence)
    }

    /// A jump to `sentence`: debounced, the start ladder (decision 85: one ramp for Play and
    /// every jump).
    mutating func jump(to sentence: Int) {
        seek(to: sentence)
        ladder = AheadPlanner.Ladder(kind: .start, anchorSentence: sentence)
    }

    /// A speed change while playing (requests-6 decision 50): the sentence playing restarts
    /// at once in the new voice (`planner` and `audio` at the new speed). Audio stored or in
    /// flight for the old speed is of another voice: none of it plays or counts. The retune
    /// ladder anchors at the playhead.
    mutating func retune(planner: AheadPlanner, audio: AudioLengthModel) {
        self.planner = planner
        self.audio = audio
        pieces = []
        flights = []
        coverage = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: [])
        playable = coverage
        restart(at: playhead)
        debouncer.seek(to: playhead, at: now)
        bypassesDebounce = true
        ladder = AheadPlanner.Ladder(kind: .retune, anchorSentence: playhead)
    }

    private mutating func restart(at sentence: Int) {
        playhead = sentence
        playedAudio = 0
        isPlaying = false
        stayed = 0
        minimumBuffer = .infinity
        playbackStartedAt = nil
    }

    mutating func run(until end: TimeInterval) {
        while Double(ticks + 1) * step <= end + 1e-9 {
            ticks += 1
            deliver()
            play()
            plan()
            if isPlaying {
                minimumBuffer = min(minimumBuffer, firstByte == nil ? storedAheadSeconds : playableAheadSeconds)
            }
        }
    }

    private func storedPiece(_ piece: PlannedPiece) -> StoredPiece {
        StoredPiece(
            bookID: "book", chapterIndex: 0, utf16Range: piece.utf16Range, sentences: piece.sentences,
            fingerprint: testVoice, duration: audio.expectedDuration(characters: piece.characterCount),
            byteCount: piece.characterCount * 1200, createdAt: testDate)
    }

    private mutating func deliver() {
        let deadline = now + 1e-9
        let arrived = flights.filter { $0.finish <= deadline }
        flights.removeAll { $0.finish <= deadline }
        pieces += arrived.map { storedPiece($0.piece) }
        if !arrived.isEmpty {
            coverage = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces)
        }
        let streaming = firstByte == nil ? [] : flights.filter { $0.firstByte <= deadline }.map { storedPiece($0.piece) }
        playable = CoverageMap(chapterIndex: 0, fingerprint: testVoice, sentences: sentences, pieces: pieces + streaming)
    }

    private mutating func play() {
        let coverage = playable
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
        let mayRequest = bypassesDebounce
            ? debouncer.budgetAllows(now: now + 1e-9) : debouncer.mayRequest(now: now + 1e-9)
        guard mayRequest else { return }
        if let last = starts.last, now - last.time < minimumSpacing - 1e-9 { return }
        guard case .request(let piece, let priority) = planner.next(coverage: coverage, demand: demand, caps: caps) else { return }
        _ = debouncer.start(now: now + 1e-9, bypassingDebounce: bypassesDebounce)
        let finish = now + latency.expectedFinish(characters: piece.characterCount)
        flights.append((piece, priority, min(now + (firstByte ?? .infinity), finish), finish))
        starts.append(Start(time: now, piece: piece, priority: priority))
    }
}
