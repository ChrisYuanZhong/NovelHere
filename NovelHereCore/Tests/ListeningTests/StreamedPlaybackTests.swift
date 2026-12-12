import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Playback
import Storage
import Testing
import TTSControl
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

// Decision 85, through the real modules (the store, the analysis, the scheduler, the
// coordinator and the renderer in offline rendering): cloud audio plays while it arrives
// (PLAN 6.7 rule 5), and a network error never makes the listener miss a sentence. The
// contract: every sentence is heard to its end, in order, none missed; a sentence is heard
// again only where a transfer broke while it was being heard: from the start of the unit
// before the sentence the audio ran out in (decision 81 (12)), never further back, and the
// sentence the break cut off counts as heard only once it is heard again. A piece that
// breaks before its item starts is discarded whole and heard once. (Decision 83's
// `WholeAnswerPlaybackTests.everySentenceIsHeardOnceInOrder` asked for no repeat at all;
// with playing while arriving, the sentence a break fell in is said again.)
//
// What the listener hears is read from the renderer: every 50 ms of rendered output, the
// item and sample it played are mapped to the sentence they lie in. With answers that know
// where their sentences lie (`TruthAudio`), by that truth, and a sentence counts as heard to
// its end only once its speech was; otherwise through that item's plan and offsets (the
// alignment's estimates while the piece arrives). An on-device item is its sentence. Only a
// position that advanced is audio heard, and an item's audio is continuous, so every
// sentence between two it was heard in was heard.

/// What the listener heard, one entry per sentence and item in the order first heard.
@MainActor
final class Ear {
    struct Heard: Equatable, CustomStringConvertible {
        var sentence: SentencePosition
        var item: RenderItemID
        var isLocal: Bool
        /// Seconds of output rendered when it was first heard.
        var at: TimeInterval

        static func == (lhs: Heard, rhs: Heard) -> Bool { lhs.sentence == rhs.sentence && lhs.item == rhs.item }

        var description: String { "\(sentence.chapterIndex):\(sentence.sentenceIndex)\(isLocal ? "L" : "")" }
    }

    private(set) var heard: [Heard] = []
    /// Seconds of output rendered so far, and when the first sound was.
    private(set) var rendered: TimeInterval = 0
    private(set) var firstSoundAt: TimeInterval?
    /// Where a cloud item's sentences lie in its piece's audio, when the answers know it.
    var truth: ((QueuedItem) -> [TruthAudio.Sentence]?)?
    /// Stretches of rendered silence (under -50 dBFS, as `SilenceDetector`), in seconds of
    /// output; a title's pause is not silence here, it is meant.
    private(set) var silences: [Range<TimeInterval>] = []
    private var silentSince: TimeInterval?
    /// The last state of every item seen in the queue.
    private(set) var items: [RenderItemID: QueuedItem] = [:]
    /// The furthest each item's position has reached: only a position past it is heard.
    private var reached: [RenderItemID: Int] = [:]
    private let coordinator: PlaybackCoordinator

    init(_ rig: ServicesRig) {
        coordinator = rig.services.coordinator
        rig.listener = { [weak self] samples, position in self?.hear(samples, at: position) }
    }

    private func hear(_ samples: [Float], at position: RenderPosition?) {
        let chunkStart = rendered
        rendered += CanonicalAudio.seconds(forSamples: samples.count)
        for item in coordinator.queue { items[item.id] = item }
        if firstSoundAt == nil, let first = samples.firstIndex(where: { $0 != 0 }) {
            firstSoundAt = rendered - CanonicalAudio.seconds(forSamples: samples.count - first)
        }
        let isTitlePause = position.flatMap { items[$0.item] }.map {
            if case .titlePause = $0.content { true } else { false }
        } ?? false
        let meanSquare = samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))
        if meanSquare <= 1e-5, !isTitlePause {
            if silentSince == nil { silentSince = chunkStart }
        } else if let since = silentSince {
            silences.append(since..<chunkStart)
            silentSince = nil
        }
        // A position that did not advance (an item held at its start or paused) is not
        // audio heard.
        guard let position, let item = items[position.item], position.sample > reached[item.id, default: 0] else { return }
        if firstHeard[item.id] == nil { firstHeard[item.id] = max(position.sample - samples.count, 0) }
        reached[item.id] = position.sample
        guard let offset = offset(of: item, at: position) else { return }
        // An item's audio is continuous: every sentence from the first it was heard in to
        // the one it is in now was heard (a revised estimate never goes back).
        let from = (heardOffsets[item.id] ?? -1) + 1
        guard offset >= from else { return }
        for index in from...offset {
            heard.append(Heard(sentence: item.sentences[index], item: item.id, isLocal: item.isLocal, at: rendered))
        }
        heardOffsets[item.id] = offset
    }

    /// The furthest sentence each item was heard in, as an index into its sentences.
    private var heardOffsets: [RenderItemID: Int] = [:]

    /// The index within the item's sentences of the sentence `position` lies in: the last
    /// whose start (by the truth, or the alignment's estimate while it arrives) it has passed.
    private func offset(of item: QueuedItem, at position: RenderPosition) -> Int? {
        switch item.content {
        case .cloud(let run):
            if let timeline = truth?(item) {
                let entry = timeline.lastIndex { $0.start <= position.seconds } ?? 0
                return item.sentences.isEmpty ? nil : min(max(entry - run.plan.firstEntry, 0), item.sentences.count - 1)
            }
            var index = 0
            for offset in run.plan.sentences.indices.dropFirst() {
                let entry = run.plan.firstEntry + offset
                guard entry < run.layout.entryCount,
                      run.layout.entryStarts[entry] <= position.seconds + CloudItemPlanner.boundaryToleranceSeconds
                else { break }
                index = offset
            }
            return item.sentences.isEmpty ? nil : min(index, item.sentences.count - 1)
        case .local:
            return item.sentences.isEmpty ? nil : 0
        case .titlePause:
            return nil
        }
    }

    var sentences: [SentencePosition] { heard.map(\.sentence) }

    /// Whether any audio of `piece` was heard.
    func hasHeard(piece: UUID) -> Bool {
        heardOffsets.keys.contains { items[$0]?.cloudRun?.pieceID == piece }
    }

    /// The longest silence once sound followed `time` (seconds of output), the one under
    /// way left out.
    func longestSilence(afterSoundFollowing time: TimeInterval) -> TimeInterval {
        let sound = silences.first { $0.contains(time) }?.upperBound ?? time
        return silences.filter { $0.lowerBound >= sound }.map { $0.upperBound - $0.lowerBound }.max() ?? 0
    }

    /// By the truth: whether the sentence of `entry`, heard in a cloud item, was heard to
    /// the end of its speech: some item of its piece played through that moment (an item
    /// plays on from where it was first heard to where it reached); nil without a truth.
    func wasHeardToItsEnd(_ entry: Heard) -> Bool? {
        guard let item = items[entry.item], let piece = item.cloudRun?.pieceID, let timeline = truth?(item),
              let sentence = timeline.first(where: { $0.position == entry.sentence })
        else { return nil }
        let end = CanonicalAudio.sampleCount(forSeconds: sentence.speechEnd - Self.endTolerance)
        return firstHeard.contains { id, first in
            items[id]?.cloudRun?.pieceID == piece && first <= end && reached[id, default: 0] >= end
        }
    }

    /// The first sample each item was heard at.
    private var firstHeard: [RenderItemID: Int] = [:]

    /// How much of a sentence's speech may go unheard at its end: the renderer is read every
    /// 50 ms, and the decoder holds 22 ms back.
    static let endTolerance: TimeInterval = 0.1

    /// Repeats `problems` found allowed (a transfer broke while its sentence was heard).
    private(set) var repeatsAllowed = 0

    /// Where a repeat may begin after `item` stopped in `sentence` because its transfer
    /// broke: the start of the unit before the one `sentence` is in (the item's confirmed
    /// entry points), or the item's start.
    func allowedRestart(after item: QueuedItem, in sentence: SentencePosition) -> SentencePosition? {
        guard case .cloud(let run) = item.content else { return nil }
        var candidates = [sentence]
        if let reached = item.reached, item.sentences.indices.contains(reached) { candidates.append(item.sentences[reached]) }
        let starts = candidates.compactMap { candidate -> Int? in
            guard let index = item.sentences.firstIndex(of: candidate) else { return nil }
            let isStart = { (j: Int) in
                j == 0 || run.layout.entryPoints.indices.contains(run.plan.firstEntry + j) && run.layout.entryPoints[run.plan.firstEntry + j]
            }
            let unit = (0...index).last(where: isStart) ?? 0
            return unit == 0 ? 0 : (0..<unit).last(where: isStart) ?? 0
        }
        return starts.min().map { item.sentences[$0] }
    }

    /// The sentence was heard only in part. By the truth: its speech was not heard to its
    /// end, whatever stopped it. Otherwise: it is the last `item` was heard in, and the item
    /// stopped there because its transfer broke (`brokenPieces`) before the audio of the
    /// rest of the sentence arrived (the item did not reach its planned end).
    private func wasCut(_ entry: Heard, at position: Int, brokenPieces: Set<UUID>) -> Bool {
        if let whole = wasHeardToItsEnd(entry) { return !whole }
        guard let item = items[entry.item], let run = item.cloudRun, brokenPieces.contains(run.pieceID),
              !heard[(position + 1)...].contains(where: { $0.item == entry.item })
        else { return false }
        guard let end = run.plan.endSample else { return true }
        return reached[entry.item, default: 0] < end - CanonicalAudio.sampleCount(forSeconds: 0.06)
    }

    /// Empty when `expected` was heard in order, each sentence to its end, none missed, and
    /// every sentence heard again was heard again right after an item whose transfer broke
    /// while it played stopped (in or after it), no further back than the start of the unit
    /// before the one it stopped in; otherwise what went wrong. A sentence the break cut
    /// off counts as heard only once it is heard again, from its start.
    /// - `brokenWhileHeard`: the pieces whose transfers broke once some of their audio had
    ///   been heard; only after those is a repeat allowed (a piece that breaks before its
    ///   item starts is discarded whole). All broken pieces when nil.
    /// - `endMayBeCut`: the last expected sentence may be heard in part (a jump or a speed
    ///   change cut it off; the part after it judges where it went on).
    func problems(
        expected: [SentencePosition], in range: Range<Int>, brokenPieces: Set<UUID>, brokenWhileHeard: Set<UUID>? = nil,
        endMayBeCut: Bool = false
    ) -> [String] {
        let brokenWhileHeard = brokenWhileHeard ?? brokenPieces
        var problems: [String] = []
        let name = { (index: Int) in "\(expected[index].chapterIndex):\(expected[index].sentenceIndex)" }
        /// The last sentence heard to its end, in order.
        var frontier = -1
        /// A sentence after `frontier` heard only in part, and the item it was heard in.
        var cut: Int?
        var lastItem: RenderItemID?
        var allowance: ClosedRange<Int>?
        for position in range {
            let entry = heard[position]
            guard let index = expected.firstIndex(of: entry.sentence) else {
                problems.append("heard \(entry), not expected")
                continue
            }
            let partial = wasCut(entry, at: position, brokenPieces: brokenPieces)
            if index > frontier {
                if index > frontier + 1 {
                    problems.append("missed \(((frontier + 1)..<index).map(name))\(cut != nil ? " (heard in part)" : "")")
                }
                frontier = partial ? index - 1 : index
                cut = partial ? index : nil
                lastItem = entry.item
                allowance = nil
                continue
            }
            if let allowance, allowance.contains(index) { continue }
            // Heard again: only right after an item whose transfer broke while it played.
            let stoppedIn = cut ?? frontier
            guard let item = lastItem.flatMap({ items[$0] }), entry.item != item.id,
                  let pieceID = item.cloudRun?.pieceID, brokenWhileHeard.contains(pieceID),
                  let restart = allowedRestart(after: item, in: expected[stoppedIn]),
                  let from = expected.firstIndex(of: restart), index >= from
            else {
                problems.append("heard \(entry) again after \(name(stoppedIn))")
                continue
            }
            repeatsAllowed += 1
            allowance = from...stoppedIn
        }
        if let cut, !(endMayBeCut && cut == expected.count - 1) { problems.append("\(name(cut)) heard only in part") }
        if frontier < expected.count - 1, cut == nil || frontier + 1 < expected.count - 1 {
            problems.append("stopped after \(frontier + 1) of \(expected.count)")
        }
        return problems
    }
}

/// The link of one case: what each request's answer does, decided when it is sent.
@MainActor
final class ScriptedLink {
    enum Fate: Equatable {
        /// The whole answer, its bytes spread evenly over `seconds`, then a clean end.
        case whole(seconds: TimeInterval)
        /// `share` of the answer's bytes over `seconds`, then the connection is lost.
        case broken(share: Double, seconds: TimeInterval)
        /// A status other than 2xx after `seconds`.
        case refused(status: Int, seconds: TimeInterval)
    }

    private struct Answer {
        var fate: Fate
        var done = false
    }

    let rig: ServicesRig
    var decide: (_ index: Int, _ text: String) -> Fate
    private var answers: [Answer] = []
    /// The pieces whose transfers broke.
    private(set) var brokenPieces: Set<UUID> = []
    /// Those of them some of whose audio `ear` had heard when they broke.
    private(set) var brokenWhileHeard: Set<UUID> = []
    weak var ear: Ear?

    init(_ rig: ServicesRig, decide: @escaping (_ index: Int, _ text: String) -> Fate = { _, text in .normal(text) }) {
        self.rig = rig
        self.decide = decide
        rig.cloud.holdAnswers(true)
    }

    var fates: [Fate] { answers.map(\.fate) }

    /// Moves every answer on to the clock's time.
    func advance() async {
        let requests = rig.cloud.requests
        while answers.count < requests.count {
            answers.append(Answer(fate: decide(answers.count, requests[answers.count].request.text)))
        }
        let now = rig.clock.now()
        var changed = false
        for index in answers.indices where !answers[index].done {
            let elapsed = now - requests[index].at
            switch answers[index].fate {
            case .whole(let seconds):
                rig.cloud.deliverPart(of: index, share: min(1, elapsed / max(seconds, 0.01)))
                if elapsed >= seconds {
                    rig.cloud.endTransfer(of: index)
                    answers[index].done = true
                }
            case .broken(let share, let seconds):
                rig.cloud.deliverPart(of: index, share: share * min(1, elapsed / max(seconds, 0.01)))
                if elapsed >= seconds {
                    let id = requests[index].request.id
                    if let piece = await rig.services.scheduler.flights.values.first(where: { $0.requestID == id })?.sink?.pieceID {
                        brokenPieces.insert(piece)
                        if ear?.hasHeard(piece: piece) == true { brokenWhileHeard.insert(piece) }
                    }
                    rig.cloud.breakTransfer(of: index)
                    answers[index].done = true
                }
            case .refused(let status, let seconds):
                guard elapsed >= seconds else { continue }
                rig.cloud.refuse(index, status: status)
                answers[index].done = true
            }
            changed = true
        }
        if changed { await rig.settle() }
    }

    @discardableResult
    func run(until condition: () async -> Bool, limit: TimeInterval, step: TimeInterval = 0.25) async -> Bool {
        var elapsed: TimeInterval = 0
        while elapsed < limit {
            await advance()
            if await condition() { return true }
            await rig.step(step)
            elapsed += step
        }
        await advance()
        return await condition()
    }

    func run(for seconds: TimeInterval, step: TimeInterval = 0.25) async {
        await run(until: { false }, limit: seconds, step: step)
    }
}

extension ScriptedLink.Fate {
    /// The planning figure (PLAN 6): the whole answer in 0.5 s + 10 ms per character.
    static func normal(_ text: String) -> Self {
        .whole(seconds: ScriptedCloud.latency(characters: text.count))
    }
}

/// A seeded generator (SplitMix64): the same seed, the same case.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x2545_F491_4F6C_DD1D
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@MainActor @Suite(.serialized) struct StreamedPlaybackTests {
    /// Two short chapters with titles: about a minute and a half of listening.
    static let shortBook = [
        "第一章", TestContent.paragraphs[1], TestContent.paragraphs[4],
        "第二章", TestContent.paragraphs[6], TestContent.paragraphs[2],
    ].joined(separator: "\n")

    /// A rig with the test config and `text`, open at its start, the link scripted.
    static func rig(_ text: String = shortBook) async throws -> (ServicesRig, BookRecord, Ear) {
        let rig = ServicesRig()
        try await rig.launch()
        _ = try await rig.importConfig()
        let book = try await rig.importBook(text)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        return (rig, book, Ear(rig))
    }

    /// Every spoken sentence of the book's chapters `chapters`, in order (titles only when
    /// `titles`).
    static func spoken(
        _ rig: ServicesRig, book: BookRecord, chapters: Range<Int>, titles: Bool = true
    ) async throws -> [SentencePosition] {
        var result: [SentencePosition] = []
        for index in chapters {
            let chapter = try await rig.chapter(index, of: book.id)
            result += chapter.sentences.indices.filter { !chapter.isSkipped($0, speakingTitle: titles) }
                .map { SentencePosition(chapterIndex: index, sentenceIndex: $0) }
        }
        return result
    }

    // MARK: - The start (decision 85: a piece plays from its first bytes again)

    /// Play: the first piece (the First Request, at most 100 characters) sounds once its first
    /// bytes are in, before its whole answer has arrived (decision 83 waited for the whole
    /// answer: about 1.0-1.5 s). Its bytes come evenly over the measured (0.2 s + 8.5 ms per
    /// character) or the planned (0.5 s + 10 ms per character) time; the on-device voice never
    /// speaks, and once playing the listener never waits.
    @Test(arguments: [false, true])
    func aStartSoundsBeforeItsFirstPieceIsWhole(measuredLink: Bool) async throws {
        let (rig, _, ear) = try await Self.rig()
        defer { rig.removeFiles() }
        let link = ScriptedLink(rig) { _, text in
            measuredLink ? .whole(seconds: 0.2 + 0.0085 * Double(text.count)) : .normal(text)
        }
        _ = try await rig.services.coordinator.play()
        #expect(await link.run(until: { ear.firstSoundAt != nil }, limit: 10, step: 0.05))
        let first = try #require(rig.cloud.requests.first)
        #expect(first.request.text.count <= FirstRequestSize.defaultCharacters)
        let sound = try #require(ear.firstSoundAt)
        let whole = measuredLink ? 0.2 + 0.0085 * Double(first.request.text.count) : ScriptedCloud.latency(characters: first.request.text.count)
        print(String(format: "decision 85, first sound %.2f s after Play (%@ link, first piece %d characters, whole after %.2f s)",
                     sound, measuredLink ? "measured" : "planned", first.request.text.count, whole))
        #expect(sound < whole)
        await link.run(for: 10)
        #expect(rig.voices.renders.isEmpty)
        #expect(rig.states.drop { $0 != .playing }.allSatisfy { $0 == .playing })
    }

    /// The first piece breaks early (at 10%, 30% and 50% of its bytes), with answers as long
    /// as their text: what arrived is heard (the chapter title and part of the next
    /// sentence), then playback goes on from the start of the sentence it broke in, or the
    /// unit before (decision 81 (12)), and the piece is asked for again from there under rule
    /// 3 (decision 83's test had the re-request start at the title, since nothing of the
    /// broken answer had been heard). With "never" the book is heard to its end, in the cloud
    /// voice, every sentence to its end and in order, a repeat only where the break fell.
    @Test(arguments: [0.1, 0.3, 0.5])
    func aFirstPieceThatBreaksEarlyIsHeardThenResumedInItsSentence(share: Double) async throws {
        let (rig, book, ear) = try await Self.rig()
        defer { rig.removeFiles() }
        try await rig.services.update(ListeningSettings.localVoiceGrace, to: .never)
        try await rig.services.update(ListeningSettings.playStartGrace, to: .never)
        rig.cloud.answerAsLongAsTheText(true)
        let link = ScriptedLink(rig) { index, text in
            index == 0 ? .broken(share: share, seconds: ScriptedCloud.latency(characters: text.count)) : .normal(text)
        }
        _ = try await rig.services.coordinator.play()
        #expect(await link.run(until: { rig.cloud.requests.count > 1 }, limit: 10, step: 0.05))
        let chapter = try await rig.chapter(0, of: book.id)
        // Asked for again from where playback goes on, inside the broken piece: the title
        // was heard whole before the break and is behind the listener.
        let retry = rig.cloud.requests[1].request.text
        #expect(rig.cloud.requests[0].request.text.contains(retry))
        #expect(!retry.hasPrefix(chapter.sentences[0].ttsText))
        let ended = await link.run(until: { rig.snapshot.state == .ended }, limit: 300, step: 0.25)
        #expect(ended, "listening did not reach the end: requests \(rig.cloud.requests.map(\.request.text.count)), heard \(ear.heard)")
        let spoken = try await Self.spoken(rig, book: book, chapters: 0..<2)
        let problems = ear.problems(expected: spoken, in: 0..<ear.heard.count, brokenPieces: link.brokenPieces)
        #expect(problems.isEmpty, "\(problems): heard \(ear.heard)")
        #expect(link.brokenPieces.count == 1)
        #expect(rig.voices.renders.isEmpty)
    }

    // MARK: - Every sentence heard, in order (the owner's rule, decision 85's contract)

    /// What a case does to the listener and the link.
    enum Kind: Int, CaseIterable, CustomStringConvertible {
        /// The streaming first piece (and, now and then, its re-request) breaks or is refused.
        case start
        /// A piece bought ahead breaks or is refused while audio is stored ahead.
        case steady
        /// Every answer comes slower, at times slower than playback: the buffer runs out
        /// and the on-device voice may speak; one piece breaks.
        case weakLink
        /// The piece that ends the first chapter breaks or is refused.
        case chapterEnd
        /// A pause and a resume, a piece breaking or refused around them.
        case pauseResume
        /// A jump anywhere in the book, the piece bought for it breaking or refused.
        case seek
        /// A speed change to 1x, 1.5x or 2x while listening; a piece after it may break.
        case speedChange
        /// A speed change while the first piece still arrives: every answer comes only a
        /// little faster than it plays, so the piece heard is arriving and its sentences'
        /// places are the alignment's estimates, which can run ahead of the audio (decision
        /// 85: the restart must not pass over the end of the sentence playing).
        case arrivingSpeedChange

        var description: String {
            ["start", "steady", "weakLink", "chapterEnd", "pauseResume", "seek", "speedChange", "arrivingSpeedChange"][rawValue]
        }
    }

    /// 144 seeded cases, 18 of each kind. Each case draws on its own, from its seed:
    /// answers that know where their sentences lie (`TruthAudio`, two cases in three; what
    /// was heard is judged by that truth) or whole 16 s copies of the fixture; chapter
    /// titles spoken or not; an on-device voice faster than the cloud (0.1 s per
    /// character), as fast (0.2 s) or slower (0.3 s); the speed a speed change goes to (1x,
    /// 1.5x or 2x: the speed tops out at 2x, `PlaybackRate.range`).
    nonisolated static let cases = Array(0..<144)

    /// The book's spoken sentences of `chapters`, with the text each is sent as.
    static func spokenTexts(
        _ rig: ServicesRig, book: BookRecord, chapters: Range<Int>, titles: Bool
    ) async throws -> [TruthAudio.Spoken] {
        var result: [TruthAudio.Spoken] = []
        for index in chapters {
            let chapter = try await rig.chapter(index, of: book.id)
            result += chapter.sentences.indices.filter { !chapter.isSkipped($0, speakingTitle: titles) }
                .map { (SentencePosition(chapterIndex: index, sentenceIndex: $0), chapter.sentences[$0].ttsText) }
        }
        return result
    }

    /// Answers that know where their sentences lie, and an ear that judges by them.
    static func answerWithTruth(_ rig: ServicesRig, book: BookRecord, ear: Ear, titles: Bool) async throws {
        rig.cloud.answerWithTruth(try await spokenTexts(rig, book: book, chapters: 0..<2, titles: titles))
        let cloud = rig.cloud
        ear.truth = { item in
            guard let run = item.cloudRun, let first = item.sentences.first else { return nil }
            return cloud.truth(
                entryCount: run.layout.entryCount, entry: run.plan.firstEntry, is: first,
                serverRate: run.layout.fingerprint?.serverRate)
        }
    }

    /// The longest rendered silence a healthy link may leave once audio plays: a sentence's
    /// longest pause (0.8 s at 1x) and the next one's lead (0.13 s), with room to spare.
    static let longestPause: TimeInterval = 1.2

    /// A fault: a broken transfer at a share of its bytes (many byte offsets over the
    /// cases), or a refusal.
    static func fault(_ text: String, _ rng: inout SeededGenerator) -> ScriptedLink.Fate {
        let latency = ScriptedCloud.latency(characters: text.count)
        if Double.random(in: 0..<1, using: &rng) < 0.2 {
            return .refused(status: [500, 503][Int.random(in: 0..<2, using: &rng)], seconds: 0.3)
        }
        let share = Double.random(in: 0.01..<0.99, using: &rng)
        return .broken(share: share, seconds: latency * Double.random(in: 0.2..<2, using: &rng))
    }

    /// Plays the short book from its start through the case's link and listener, and checks
    /// the contract: every sentence heard, in order, none missed; a sentence heard again
    /// only where a transfer broke while it was heard (from the unit before at most); the end
    /// of the book reached (no hang). On-device sentences count as heard. A jump and a speed
    /// change start again where they land (a speed change: the sentence playing, from its
    /// start, decision 50).
    @Test(arguments: cases)
    func everySentenceIsHeardInOrderAndRepeatsOnlyWhereATransferBrokeWhileHeard(seed: Int) async throws {
        let kind = Kind(rawValue: seed % Kind.allCases.count)!
        var rng = SeededGenerator(seed: UInt64(seed))
        let (rig, book, ear) = try await Self.rig()
        defer { rig.removeFiles() }
        // The arriving speed change is judged by the truth always: estimates cannot see
        // where they ran ahead.
        let truthAnswers = Int.random(in: 0..<3, using: &rng) < 2 || kind == .arrivingSpeedChange
        let titles = Bool.random(using: &rng)
        rig.voices.secondsPerCharacter = [0.1, 0.2, 0.3].randomElement(using: &rng)!
        let newSpeed = [1.0, 1.5, 2].randomElement(using: &rng)!
        if !titles { try await rig.services.update(ListeningSettings.speaksChapterTitles, to: false) }
        if truthAnswers { try await Self.answerWithTruth(rig, book: book, ear: ear, titles: titles) }
        if kind == .speedChange || kind == .arrivingSpeedChange, newSpeed == 1 { await rig.services.coordinator.setRate(2) }
        let spoken = try await Self.spoken(rig, book: book, chapters: 0..<2, titles: titles)
        let chapterOne = try await rig.chapter(0, of: book.id)
        let lastOfChapterOne = try #require(chapterOne.sentences.last { !$0.isSkipped }?.ttsText)

        var faulted: Set<Int> = []
        var faultRNG = SeededGenerator(seed: UInt64(seed) &+ 1_000_003)
        let faultyIndex = Int.random(in: 1...3, using: &rng)
        let alsoTheRetry = Double.random(in: 0..<1, using: &rng) < 0.3
        let pace = Double.random(in: 0.3..<1.3, using: &rng)
        let weakFault = Int.random(in: 0...4, using: &rng)
        let eventAt = Double.random(in: 1..<25, using: &rng)
        // Under the 20 s that keep the audio ready: a cold resume says the sentence again
        // from its start, on purpose.
        let pauseFor = Double.random(in: 0.5..<19, using: &rng)
        let target = spoken[Int.random(in: 0..<spoken.count, using: &rng)]
        let faultAfterChange = Double.random(in: 0..<1, using: &rng) < 0.5
        let arrivalPace = Double.random(in: 1.03..<1.12, using: &rng)
        var eventDone = false
        let link = ScriptedLink(rig) { index, text in
            let fault: Bool
            switch kind {
            case .start: fault = index == 0 || (alsoTheRetry && index == 1)
            case .steady: fault = index == faultyIndex
            case .weakLink:
                if index == weakFault { fault = true } else {
                    // Delivered at `pace` seconds per second of its audio.
                    let seconds = Double(AzureAudio.answer(forCharacters: text.count).count) / 6_000
                    return .whole(seconds: max(ScriptedCloud.latency(characters: text.count), seconds * pace))
                }
            case .chapterEnd: fault = text.contains(lastOfChapterOne) && faulted.count < 2
            case .pauseResume, .seek: fault = eventDone && faulted.isEmpty
            case .speedChange: fault = faultAfterChange && eventDone && faulted.isEmpty
            case .arrivingSpeedChange:
                // Its audio arrives at `arrivalPace` × the speed it plays at.
                return .whole(seconds: max(ScriptedCloud.latency(characters: text.count), rig.cloud.answerSeconds(of: index) / arrivalPace))
            }
            guard fault else { return .normal(text) }
            faulted.insert(index)
            return Self.fault(text, &faultRNG)
        }
        link.ear = ear

        _ = try await rig.services.coordinator.play()
        var split: Int?
        var changedAt: Int?
        var changedAtOutput: TimeInterval?
        var estimateAhead = false
        switch kind {
        case .pauseResume:
            await link.run(for: eventAt)
            await rig.services.coordinator.pause()
            eventDone = true
            await link.run(for: pauseFor)
            _ = try await rig.services.coordinator.play()
        case .seek:
            await link.run(for: eventAt)
            let chapter = try await rig.chapter(target.chapterIndex, of: book.id)
            split = ear.heard.count
            try await rig.services.coordinator.seek(to: TextPosition(
                chapterIndex: target.chapterIndex, utf16Offset: chapter.sentences[target.sentenceIndex].sentence.range.lowerBound))
            eventDone = true
        case .speedChange, .arrivingSpeedChange:
            await link.run(until: { rig.snapshot.state == .playing && ear.firstSoundAt != nil }, limit: 30)
            if kind == .speedChange {
                await link.run(for: eventAt)
            } else {
                // While the first piece arrives, at a moment when the alignment's estimate
                // has run ahead of the audio (the highlight is on a sentence the audio has
                // not reached), when there is one in its first 2 to 14 s.
                let coordinator = rig.services.coordinator
                await link.run(for: 2, step: 0.05)
                estimateAhead = await link.run(until: {
                    coordinator.playingItem?.cloudRun?.layout.isArriving == true
                        && ear.heard.last.map {
                            !$0.isLocal && coordinator.playhead > $0.sentence && ear.wasHeardToItsEnd($0) == false
                        } == true
                }, limit: eventAt / 2, step: 0.05)
            }
            split = ear.heard.count
            changedAt = rig.states.count
            changedAtOutput = ear.rendered
            await rig.services.coordinator.setRate(newSpeed)
            eventDone = true
        default:
            break
        }
        let ended = await link.run(until: { rig.snapshot.state == .ended }, limit: 600, step: 0.5)

        let summary = "case \(seed) (\(kind), truth \(truthAnswers), titles \(titles), on-device \(rig.voices.secondsPerCharacter) s, to \(newSpeed)x): fates \(link.fates), broken \(link.brokenPieces.count) (\(link.brokenWhileHeard.count) while heard), heard \(ear.heard)"
        #expect(ended, "listening did not reach the end of the book: \(summary)")
        #expect(rig.cloud.truthMisses.isEmpty, "answers without a truth: \(rig.cloud.truthMisses): \(summary)")
        let broken = link.brokenPieces
        let brokenWhileHeard = link.brokenWhileHeard
        if let split {
            let before = Array(ear.heard[..<split].map(\.sentence))
            let reached = before.last.flatMap { spoken.firstIndex(of: $0) } ?? -1
            // The jump or the speed change may cut off the sentence it came in.
            let beforeProblems = ear.problems(
                expected: Array(spoken[...max(reached, 0)]), in: 0..<split, brokenPieces: broken,
                brokenWhileHeard: brokenWhileHeard, endMayBeCut: true)
            #expect(reached < 0 || beforeProblems.isEmpty, "before the \(kind): \(beforeProblems): \(summary)")
            let after = Array(ear.heard[split...].map(\.sentence))
            let resumed = try #require(after.first.flatMap { spoken.firstIndex(of: $0) }, "nothing after the \(kind): \(summary)")
            if kind == .seek {
                // A jump starts at its sentence, or at the start of its sentence's unit.
                let targetIndex = try #require(spoken.firstIndex(of: target))
                #expect(resumed <= targetIndex && resumed >= targetIndex - 1, "the jump to \(target) began at \(after.first!): \(summary)")
            } else if split > 0 {
                // A speed change says the sentence playing again from its start: by what
                // was heard, never past the first sentence not heard to its end (decision
                // 85: not where an estimate ran ahead of the audio), and no further back
                // than the unit before (arriving audio steps back a unit, as at a break).
                let last = ear.heard[split - 1]
                let lastIndex = try #require(spoken.firstIndex(of: last.sentence))
                let firstUnheard = ear.wasHeardToItsEnd(last) == true ? lastIndex + 1 : lastIndex
                let earliest = ear.items[last.item].flatMap { ear.allowedRestart(after: $0, in: last.sentence) }
                    .flatMap { spoken.firstIndex(of: $0) } ?? lastIndex - 1
                #expect(resumed <= firstUnheard && resumed >= min(earliest, lastIndex - 1),
                        "the speed change in \(last) began at \(after.first!): \(summary)")
            }
            let afterProblems = ear.problems(
                expected: Array(spoken[resumed...]), in: split..<ear.heard.count, brokenPieces: broken,
                brokenWhileHeard: brokenWhileHeard)
            #expect(afterProblems.isEmpty, "after the \(kind): \(afterProblems): \(summary)")
        } else {
            let problems = ear.problems(
                expected: spoken, in: 0..<ear.heard.count, brokenPieces: broken, brokenWhileHeard: brokenWhileHeard)
            #expect(problems.isEmpty, "\(problems): \(summary)")
        }
        // A piece bought ahead that breaks has not started: no repeat (the brief's "a break
        // in a piece bought ahead: expect no repeat").
        if kind == .steady { #expect(ear.repeatsAllowed == 0, "a repeat after a piece bought ahead broke: \(summary)") }
        let local = ear.heard.filter(\.isLocal).count
        let byTruth = ear.heard.count { ear.wasHeardToItsEnd($0) != nil }
        print("decision 85 end to end, \(seed) \(kind): \(rig.cloud.requests.count) requests, \(broken.count) broken while arriving, \(ear.repeatsAllowed) repeats after a break, \(local) on-device sentences, \(byTruth) of \(ear.heard.count) heard judged by the truth\(estimateAhead ? ", changed while the estimate ran ahead" : "")")
        if truthAnswers, ear.heard.contains(where: { !$0.isLocal }) { #expect(byTruth > 0, "nothing judged by the truth: \(summary)") }
        // A speed change on a healthy link: no gap once audio at the new speed has started,
        // in what the listener hears (rendered silence) and in what the player shows.
        if kind == .speedChange, let changedAt, let changedAtOutput, faulted.isEmpty {
            let after = rig.states.dropFirst(changedAt).drop { $0 != .playing }
            let gap = after.prefix { $0 != .ended }.contains(.waitingForNetwork)
            #expect(!gap, "a gap after the speed change to \(newSpeed)x: \(Array(after.prefix(80))): \(summary)")
            let silence = ear.longestSilence(afterSoundFollowing: changedAtOutput)
            #expect(silence < Self.longestPause, "\(silence) s of silence after the speed change to \(newSpeed)x: \(summary)")
        }
    }
}
