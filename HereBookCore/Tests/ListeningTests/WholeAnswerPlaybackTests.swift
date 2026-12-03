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

// Decision 83, through the real modules (the store, the analysis, the scheduler, the
// coordinator and the renderer in offline rendering): a cloud piece plays only once its
// whole answer has arrived and been kept. The owner's rule: "the user should never miss a
// sentence due to network errors. then, if an error happened, we shouldn't let the user
// hear the same sentence twice. we should discard it and request that sentence again."
//
// What the listener hears is read from the renderer: every 50 ms of rendered output, the
// item and sample it played are mapped back to the unit of at most two sentences it lies in
// (decision 81) through that item's own plan and stored offsets (an on-device sentence is
// its sentence). A sentence is heard in one item at most; the sentences heard, in order,
// are those of the book from where listening began.

/// What the listener heard: the sentences of the unit every item played at every 50 ms of
/// rendered output, one entry per sentence and item in the order they were first heard.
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
    private var items: [RenderItemID: QueuedItem] = [:]
    /// The furthest each item's position has reached: only a position past it is heard.
    private var reached: [RenderItemID: Int] = [:]
    private let coordinator: PlaybackCoordinator

    init(_ rig: ServicesRig) {
        coordinator = rig.services.coordinator
        rig.listener = { [weak self] samples, position in self?.hear(samples, at: position) }
    }

    private func hear(_ samples: [Float], at position: RenderPosition?) {
        rendered += CanonicalAudio.seconds(forSamples: samples.count)
        for item in coordinator.queue { items[item.id] = item }
        if firstSoundAt == nil, let first = samples.firstIndex(where: { $0 != 0 }) {
            firstSoundAt = rendered - CanonicalAudio.seconds(forSamples: samples.count - first)
        }
        // A position that did not advance (an item held at its start or paused) is not
        // audio heard.
        guard let position, let item = items[position.item], position.sample > reached[item.id, default: 0] else { return }
        reached[item.id] = position.sample
        for sentence in sentences(of: item, at: position) {
            let entry = Heard(sentence: sentence, item: item.id, isLocal: item.isLocal, at: rendered)
            if !heard.contains(entry) { heard.append(entry) }
        }
    }

    /// The sentences of the unit `position` lies in (a unit of stored audio is at most two
    /// sentences, decision 81; the coordinator follows units), by the item's stored offsets
    /// for a cloud item; an on-device item is its sentence.
    private func sentences(of item: QueuedItem, at position: RenderPosition) -> ArraySlice<SentencePosition> {
        switch item.content {
        case .cloud(let run):
            let found = CloudItemPlanner.runIndex(atSeconds: position.seconds, plan: run.plan, layout: run.layout)
            let index = min(max(found, 0), run.plan.sentences.count - 1)
            let end = CloudItemPlanner.nextUnitIndex(after: index, plan: run.plan, layout: run.layout) ?? run.plan.sentences.count
            return item.sentences[index..<end]
        case .local:
            return item.sentences[...]
        case .titlePause:
            return []
        }
    }

    /// The sentences heard, in order.
    var sentences: [SentencePosition] { heard.map(\.sentence) }

    /// Empty when `expected` was heard exactly, every sentence once and in order; otherwise
    /// what went wrong.
    func problems(expected: [SentencePosition], in range: Range<Int>) -> [String] {
        let got = Array(heard[range])
        var problems: [String] = []
        let sentences = got.map(\.sentence)
        let twice = Dictionary(grouping: sentences, by: { $0 }).filter { $0.value.count > 1 }.keys
        if !twice.isEmpty { problems.append("heard twice: \(twice.sorted().map { "\($0.chapterIndex):\($0.sentenceIndex)" })") }
        let missed = expected.filter { !sentences.contains($0) }
        if !missed.isEmpty { problems.append("missed: \(missed.map { "\($0.chapterIndex):\($0.sentenceIndex)" })") }
        if sentences != expected { problems.append("heard \(got) instead of \(expected.count) in order") }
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
    /// Decides the fate of request `index` (its text, the time it was sent).
    var decide: (_ index: Int, _ text: String) -> Fate
    private var answers: [Answer] = []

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

    /// Steps the rig (`step` seconds at a time) and the link until `condition` holds, at
    /// most `limit` seconds. True when it held.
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

@MainActor @Suite(.serialized) struct WholeAnswerPlaybackTests {
    /// Two short chapters: about a minute and a half of listening.
    static let shortBook = [
        "第一章", TestContent.paragraphs[1], TestContent.paragraphs[4],
        "第二章", TestContent.paragraphs[6], TestContent.paragraphs[2],
    ].joined(separator: "\n")

    /// A rig with the test config and `text`, open at its start, the link scripted.
    static func rig(_ text: String = shortBook, requestSize: Int? = nil) async throws -> (ServicesRig, BookRecord, Ear) {
        let rig = ServicesRig()
        try await rig.launch()
        let configs = try await rig.importConfig()
        if let requestSize {
            for id in configs { try await rig.services.setConfigRequestSize(requestSize, id: id) }
        }
        let book = try await rig.importBook(text)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        return (rig, book, Ear(rig))
    }

    /// Every spoken sentence of the book's chapters `chapters`, in order.
    static func spoken(_ rig: ServicesRig, book: BookRecord, chapters: Range<Int>) async throws -> [SentencePosition] {
        var result: [SentencePosition] = []
        for index in chapters {
            let chapter = try await rig.chapter(index, of: book.id)
            result += chapter.sentences.indices.filter { !chapter.sentences[$0].isSkipped }
                .map { SentencePosition(chapterIndex: index, sentenceIndex: $0) }
        }
        return result
    }

    // MARK: - Time to first sound (PLAN 6, decision 83's cost)

    /// The start waits for the whole first piece: with the 100-character First Request and
    /// the planning figure (0.5 s + 10 ms per character) its audio is stored about 1.5 s
    /// after the request, inside the default 10 s wait of a Play or a move (decision 84),
    /// and inside the buffer's 4 s too: the on-device voice never speaks. With the
    /// measured figure (0.2 s + 8.5 ms per character) about 1.05 s.
    @Test(arguments: [false, true])
    func aStartPlaysItsWholeFirstPieceWithinTheGrace(measuredLink: Bool) async throws {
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
        let wanted = measuredLink ? 0.2 + 0.0085 * Double(first.request.text.count) : ScriptedCloud.latency(characters: first.request.text.count)
        print(String(format: "first sound %.2f s after Play (%@ link, first piece %d characters, whole after %.2f s)",
                     sound, measuredLink ? "measured" : "planned", first.request.text.count, wanted))
        #expect(sound >= wanted)
        #expect(sound < wanted + 0.2)
        #expect(sound < ListeningPreferences().playStartGrace.seconds ?? .infinity)
        #expect(sound < ListeningPreferences().localVoiceGrace.seconds ?? .infinity)
        await link.run(for: 10)
        #expect(rig.voices.renders.isEmpty)
        #expect(rig.states.drop { $0 != .playing }.allSatisfy { $0 == .playing })
    }
    // MARK: - A broken answer is discarded whole and asked for again

    /// Part of the first piece arrives: nothing of it is queued or heard. Its transfer
    /// breaks: nothing of it is stored, and one request of at most 80 characters (rule 3)
    /// asks again from the same sentence. Once that answer is whole and stored it plays,
    /// and the book is heard once, in order.
    @Test func aFirstPieceThatBreaksIsNeverHeardAndIsAskedForAgainFromItsSentence() async throws {
        let (rig, book, ear) = try await Self.rig()
        defer { rig.removeFiles() }
        // The Play waits 4 s, as before decision 84: the re-request must be whole inside it.
        try await rig.services.update(ListeningSettings.playStartGrace, to: .seconds4)
        let link = ScriptedLink(rig) { index, text in index == 0 ? .broken(share: 0.7, seconds: 1.2) : .normal(text) }
        _ = try await rig.services.coordinator.play()
        await link.run(until: { (rig.cloud.requests.first?.delivered ?? 0) > 0 }, limit: 2, step: 0.05)
        let piece = try #require(await rig.services.scheduler.flights.values.first?.sink?.pieceID)
        let sent = try #require(rig.cloud.requests.first?.at)
        await link.run(until: { rig.clock.now() >= sent + 1.1 }, limit: 2, step: 0.05)
        try #require((rig.cloud.requests.first?.delivered ?? 0) > 20_000, "audio of the first piece arrived")
        #expect(rig.services.coordinator.queue.isEmpty)
        #expect(ear.firstSoundAt == nil)
        #expect(rig.snapshot.state == .waitingForNetwork)

        // The transfer breaks 1.2 s after it was sent. The re-request (about 1.3 s with the
        // planning figure) is whole inside the 4 s grace, so the on-device voice never speaks.
        let broke = sent + 1.2
        #expect(await link.run(until: { rig.cloud.requests.count > 1 }, limit: 10))
        #expect(try !rig.pieceRows(bookID: book.id).contains { $0.id == piece })
        #expect(!rig.audioFiles().partial.contains { $0.contains(piece.uuidString.lowercased()) })
        let chapter = try await rig.chapter(0, of: book.id)
        let again = rig.cloud.requests.filter { $0.at >= broke }
        #expect(again.count == 1)
        let retry = try #require(again.first)
        #expect(retry.request.text.count <= RequestSize.smallPieceCharacters)
        #expect(retry.request.text.hasPrefix(chapter.sentences[0].ttsText))
        #expect(rig.cloud.requests[0].request.text.hasPrefix(retry.request.text))
        #expect(ear.firstSoundAt == nil)

        // Whole, stored, played from the first sentence; then the book, once and in order.
        #expect(await link.run(until: { rig.snapshot.state == .ended }, limit: 300, step: 0.5))
        let spoken = try await Self.spoken(rig, book: book, chapters: 0..<2)
        let problems = ear.problems(expected: spoken, in: 0..<ear.heard.count)
        #expect(problems.isEmpty, "\(problems)")
        #expect(rig.voices.renders.isEmpty)
        #expect(try rig.storeProblems() == [])
    }

    /// The first piece breaks early, with answers as long as their text: its re-request
    /// (rule 3: no larger than what arrived) is the chapter title alone, about a second of
    /// audio, which plays out before the start ladder's 3 s are heard. The ladder's later
    /// step then goes at once (audio must start) instead of waiting for a stay that nothing
    /// is left to fill: with "never" the book is heard to its end, every sentence once and
    /// in order, in the cloud voice, on a healthy link.
    @Test(arguments: [0.1, 0.3, 0.5])
    func aFirstPieceThatBreaksEarlyDoesNotLeaveTheStartWaiting(share: Double) async throws {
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
        #expect(rig.cloud.requests[1].request.text.hasPrefix(chapter.sentences[0].ttsText))
        let ended = await link.run(until: { rig.snapshot.state == .ended }, limit: 300, step: 0.25)
        #expect(ended, "listening did not reach the end: requests \(rig.cloud.requests.map(\.request.text.count)), heard \(ear.heard)")
        let spoken = try await Self.spoken(rig, book: book, chapters: 0..<2)
        let problems = ear.problems(expected: spoken, in: 0..<ear.heard.count)
        #expect(problems.isEmpty, "\(problems)")
        #expect(rig.voices.renders.isEmpty)
    }

    /// The story twice in one chapter, so that a request of 600 characters fits.
    static let longBook = (Array(TestContent.paragraphs[1...14]) + Array(TestContent.paragraphs[1...14])).joined(separator: "\n")

    /// A piece breaks while the listener is more than a minute of stored audio behind it:
    /// nothing audible changes (no wait, no on-device voice), the piece is asked for again
    /// from its first sentence in at most 80 characters (here one sentence of 113: a piece
    /// is never less than a sentence), and everything is heard once.
    @Test func aPieceThatBreaksAMinuteAheadOfTheListenerChangesNothingAudible() async throws {
        let (rig, book, ear) = try await Self.rig(Self.longBook, requestSize: 600)
        defer { rig.removeFiles() }
        let link = ScriptedLink(rig) { index, text in
            guard index == 2 else { return .normal(text) }
            return .broken(share: 0.5, seconds: 2)
        }
        _ = try await rig.services.coordinator.play()
        #expect(await link.run(until: { rig.cloud.requests.count > 2 }, limit: 60))
        let third = rig.cloud.requests[2]
        await link.run(until: { rig.clock.now() >= third.at + 2 }, limit: 5, step: 0.05)
        let breakTime = rig.clock.now()
        let storedAhead = rig.snapshot.buffer.storedAheadSeconds
        #expect(storedAhead > 60, "\(storedAhead) s stored ahead when it broke")

        #expect(await link.run(until: { rig.cloud.requests.contains { $0.at >= breakTime } }, limit: 30))
        let retry = try #require(rig.cloud.requests.first { $0.at >= breakTime })
        #expect(third.request.text.hasPrefix(retry.request.text))
        // At most 80 characters, or the one sentence it starts with when that is longer
        // (a piece is never less than a sentence).
        let chapter = try await rig.chapter(0, of: book.id)
        let retryStart = try #require(chapter.sentences.firstIndex { retry.request.text.hasPrefix($0.ttsText) && !$0.isSkipped })
        #expect(retry.request.text.count <= RequestSize.smallPieceCharacters || retry.request.text == chapter.sentences[retryStart].ttsText)

        // Listen past the place of the broken piece.
        #expect(await link.run(until: {
            (ear.sentences.last?.sentenceIndex ?? 0) > retryStart + 3
        }, limit: 400, step: 0.5))
        let states = rig.states.drop { $0 != .playing }
        #expect(states.allSatisfy { $0 == .playing }, "\(Set(states))")
        #expect(rig.voices.renders.isEmpty)
        let reached = try #require(ear.sentences.last)
        let spoken = try await Self.spoken(rig, book: book, chapters: 0..<1)
        let upTo = try #require(spoken.firstIndex(of: reached))
        let problems = ear.problems(expected: Array(spoken[...upTo]), in: 0..<ear.heard.count)
        #expect(problems.isEmpty, "\(problems)")
    }

    // MARK: - Every sentence once, in order (the owner's rule)

    /// What a case does to the listener and the link.
    enum Kind: Int, CaseIterable, CustomStringConvertible {
        /// The first piece (and, now and then, its re-request) breaks or is refused.
        case start
        /// A later piece breaks or is refused while audio is stored ahead.
        case steady
        /// Every answer comes slower, at times slower than playback: the buffer runs out
        /// and the on-device voice may speak; one piece breaks.
        case weakLink
        /// The piece that ends the first chapter breaks or is refused.
        case chapterEnd
        /// A pause and a resume, a piece breaking or refused around them.
        case pauseResume
        /// A seek anywhere in the book, the piece bought for it breaking or refused.
        case seek

        var description: String {
            ["start", "steady", "weakLink", "chapterEnd", "pauseResume", "seek"][rawValue]
        }
    }

    /// 216 seeded cases, 36 of each kind.
    nonisolated static let cases = Array(0..<216)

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

    /// Plays the short book from its start through the case's link and listener and checks
    /// that every sentence was heard once, in order, none twice and none missed, and that
    /// listening reached the end of the book (no hang). On-device sentences count as heard.
    @Test(arguments: cases)
    func everySentenceIsHeardOnceInOrder(seed: Int) async throws {
        let kind = Kind(rawValue: seed % Kind.allCases.count)!
        var rng = SeededGenerator(seed: UInt64(seed))
        let (rig, book, ear) = try await Self.rig()
        defer { rig.removeFiles() }
        let spoken = try await Self.spoken(rig, book: book, chapters: 0..<2)
        let chapterOne = try await rig.chapter(0, of: book.id)
        let lastOfChapterOne = try #require(chapterOne.sentences.last { !$0.isSkipped }?.ttsText)

        // The faults of the case, by request.
        var faulted: Set<Int> = []
        var faultRNG = SeededGenerator(seed: UInt64(seed) &+ 1_000_003)
        let faultyIndex = Int.random(in: 1...3, using: &rng)
        let alsoTheRetry = Double.random(in: 0..<1, using: &rng) < 0.3
        let pace = Double.random(in: 0.3..<1.3, using: &rng)
        let weakFault = Int.random(in: 0...4, using: &rng)
        let eventAt = Double.random(in: 1..<25, using: &rng)
        let pauseFor = Double.random(in: 0.5..<20, using: &rng)
        let target = spoken[Int.random(in: 0..<spoken.count, using: &rng)]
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
            }
            guard fault else { return .normal(text) }
            faulted.insert(index)
            return Self.fault(text, &faultRNG)
        }

        _ = try await rig.services.coordinator.play()
        var split: Int?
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
        default:
            break
        }
        let ended = await link.run(until: { rig.snapshot.state == .ended }, limit: 600, step: 0.5)

        let summary = "case \(seed) (\(kind)): fates \(link.fates), heard \(ear.heard)"
        #expect(ended, "listening did not reach the end of the book: \(summary)")
        if let split {
            let before = Array(ear.heard[..<split].map(\.sentence))
            let after = Array(ear.heard[split...].map(\.sentence))
            let reached = before.last.flatMap { spoken.firstIndex(of: $0) } ?? -1
            #expect(ear.problems(expected: Array(spoken[...reached]), in: 0..<split).isEmpty, "before the seek: \(summary)")
            let resumed = try #require(after.first.flatMap { spoken.firstIndex(of: $0) }, "nothing after the seek: \(summary)")
            let targetIndex = try #require(spoken.firstIndex(of: target))
            // A seek starts at its sentence, or at the start of its sentence's unit (at most
            // two sentences, decision 81).
            #expect(resumed <= targetIndex && resumed >= targetIndex - 1, "the seek to \(target) began at \(after.first!): \(summary)")
            #expect(ear.problems(expected: Array(spoken[resumed...]), in: split..<ear.heard.count).isEmpty, "after the seek: \(summary)")
        } else {
            let problems = ear.problems(expected: spoken, in: 0..<ear.heard.count)
            #expect(problems.isEmpty, "\(problems): \(summary)")
        }
    }
}

