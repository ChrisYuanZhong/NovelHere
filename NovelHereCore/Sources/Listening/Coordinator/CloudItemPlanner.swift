import AudioCodec
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

/// One piece of cloud audio as the coordinator builds items from it: where each of its
/// entries starts and whether audio may be entered there. Made from a stored piece (its
/// aligned offsets) or from a response still arriving (its provisional offsets), so the
/// planner and the position follower read both the same way.
struct PieceLayout: Sendable, Equatable {
    let pieceID: UUID
    let configID: String
    /// The cloud voice's name (`VoiceFingerprint.voice`), for the snapshot.
    let voiceName: String
    /// The piece's voice settings, speed included; nil only in tests that build a layout by
    /// hand.
    let fingerprint: VoiceFingerprint?
    let isArriving: Bool
    /// Start of each entry on the piece's timeline, seconds at 1x.
    let entryStarts: [TimeInterval]
    /// Audio may be entered at the entry (PLAN 6.4 rule 3: the piece start always, other
    /// entries at a detected silence; in a stored piece also where no unit would otherwise
    /// last more than two sentences, at the aligner's estimate: `boundedUnits`). For
    /// entering audio at the listener's command (a seek, a tap, a step, a resume) and for a
    /// join of two sources with no hand-off in between (`CloudItemPlanner.Entry.entryPoint`);
    /// never after a hand-off or the on-device voice (`detectedEntryPoints`).
    let entryPoints: [Bool]
    /// The piece start and the entries at a silence the aligner detected
    /// (`StoredPiece.SentenceOffset.isEntryPoint`; in a response still arriving, in the audio
    /// that has arrived): `entryPoints` before `boundedUnits`. Where a pause can be put in
    /// during continuous listening (the title pause), since only there does the audio pause
    /// by itself, and the only entries at which audio comes back after the on-device voice
    /// or a hand-off (`CloudItemPlanner.Entry.detectedPause`: the hand-back rule, decision
    /// 83).
    let detectedEntryPoints: [Bool]
    /// The piece is a fallback's audio (a download or the Short-term Buffer), played by
    /// Play First (requests-6 decision 51), not audio of a current voice: what the status
    /// line names. Nil for current audio.
    var fallback: FallbackAudioLabel?

    var entryCount: Int { entryStarts.count }

    /// A fallback's audio, played as a source of its own (Play First).
    var isFallback: Bool { fallback != nil }

    /// A highlight and skip unit begins at the entry (PLAN 6.4 rule 3: sentences separated
    /// by a boundary audio may not be entered at are one unit). While the response arrives
    /// every entry begins one: highlight inside an unfinished response follows the
    /// estimates (PLAN 6.7 rule 5).
    func beginsUnit(at entry: Int) -> Bool {
        isArriving || entryPoints[entry]
    }

    /// `detectedEntryPoints` nil: the same as `entryPoints` (a layout made by hand, or one
    /// whose entry points are all detected).
    init(
        pieceID: UUID, configID: String, voiceName: String, fingerprint: VoiceFingerprint? = nil, isArriving: Bool,
        entryStarts: [TimeInterval], entryPoints: [Bool], detectedEntryPoints: [Bool]? = nil
    ) {
        self.pieceID = pieceID
        self.configID = configID
        self.voiceName = voiceName
        self.fingerprint = fingerprint
        self.isArriving = isArriving
        self.entryStarts = entryStarts
        self.entryPoints = entryPoints
        self.detectedEntryPoints = detectedEntryPoints ?? entryPoints
    }

    /// The speed the audio was made at: its fingerprint's server rate (`PlaybackRate.ssmlRate`
    /// text), 1 without one (1x, a Fixed Speed voice, or a layout made by hand).
    var speed: Double {
        fingerprint.map(Self.speed(of:)) ?? PlaybackRate.normal
    }

    /// A stored piece: its aligned offsets, or for a piece that could not be aligned the
    /// duration shared out among its entries; its units at most two sentences long
    /// (`boundedUnits`). `entryDurations` is that share as the piece's `CoverageMap` counts
    /// it, by what each sentence says (`CoverageMap.entryDurations(ofPiece:)`, decision 121);
    /// without it the entries weigh the length of their stored ranges.
    init(stored piece: StoredPiece, configID: String, entryDurations: [TimeInterval]? = nil) {
        if let offsets = piece.sentenceOffsets, offsets.count == piece.sentences.count, !offsets.isEmpty {
            let detected = Self.points(offsets)
            self.init(
                pieceID: piece.id, configID: configID, voiceName: piece.fingerprint.voice, fingerprint: piece.fingerprint,
                isArriving: false, entryStarts: offsets.map(\.time), entryPoints: Self.boundedUnits(detected),
                detectedEntryPoints: detected)
        } else {
            let durations = entryDurations.flatMap { $0.count == piece.sentences.count ? $0 : nil } ?? piece.entryDurations()
            var start: TimeInterval = 0
            let starts = durations.map { duration -> TimeInterval in
                defer { start += duration }
                return start
            }
            let detected = starts.indices.map { $0 == 0 }
            self.init(
                pieceID: piece.id, configID: configID, voiceName: piece.fingerprint.voice, fingerprint: piece.fingerprint,
                isArriving: false, entryStarts: starts, entryPoints: Self.boundedUnits(detected),
                detectedEntryPoints: detected)
        }
    }

    /// Decision 81: where the audio may be entered must not hang on a pause measurement
    /// tuned to one voice. The aligner's entry points (a silence of at least 0.12 s ÷ the
    /// speed at -50 dBFS, placed with confidence) are where a sentence can be entered
    /// cleanly; a voice whose pauses miss that test, or a noise floor above it, would leave
    /// a whole stored piece one unit, and a step forward would skip the rest of it, a tap
    /// would start far from its sentence. So in a stored piece no unit lasts more than two
    /// sentences: walking back from the piece's end (where the next piece starts, always an
    /// entry point), an entry two or more entries before the next entry point becomes one,
    /// entered at the aligner's estimate of its start with `JoinPolicy`'s fade-in.
    ///
    /// An estimate is not a pause. Where no silence was found it shares out the time
    /// between the nearest assigned silences (or the piece's ends) by character count, so
    /// its error grows with the distance to them and can be seconds: an entry there may
    /// start inside a word, say part of a short sentence again, or pass over part of one,
    /// and the highlight is off by as much. That is still far better than a unit lasting
    /// the whole piece for a step or a tap: the worst a unit of two does is one sentence a
    /// step passes over. Promoted entries are for entering audio at the listener's own
    /// command (a seek, a tap, a step, a resume) and for a join of two sources with no
    /// hand-off between them: a pause is put in only at a detected one, and after the
    /// on-device voice or a hand-off audio comes back only there too
    /// (`detectedEntryPoints`, the hand-back rule, decision 83), so the on-device voice
    /// then reads on to the next piece start or detected pause. Arriving audio keeps its
    /// confirmed entry points: its estimates of sentences that have not arrived would be
    /// entered in audio not there.
    static func boundedUnits(_ points: [Bool]) -> [Bool] {
        var bounded = points
        var nextEntryPoint = points.count
        for entry in points.indices.reversed() {
            if !bounded[entry], nextEntryPoint - entry >= 2 { bounded[entry] = true }
            if bounded[entry] { nextEntryPoint = entry }
        }
        return bounded
    }

    /// A response still arriving: its provisional offsets, or before the first estimate the
    /// sentences' characters at the default pace at the piece's speed (design-2 §1.7: the
    /// audio is made at the speed), where only the piece start may be entered.
    init(arriving piece: ArrivingPiece, sentences: [TTSSentence]) {
        if let offsets = piece.provisionalOffsets, offsets.count == piece.spokenSentences.count, !offsets.isEmpty {
            self.init(
                pieceID: piece.pieceID, configID: piece.configID, voiceName: piece.fingerprint.voice,
                fingerprint: piece.fingerprint, isArriving: true, entryStarts: offsets.map(\.time),
                entryPoints: Self.points(offsets))
        } else {
            let pace = BufferPolicy.defaultSecondsPerCharacter / Self.speed(of: piece.fingerprint)
            var start: TimeInterval = 0
            let starts = piece.spokenSentences.map { index -> TimeInterval in
                defer {
                    let characters = sentences.indices.contains(index) ? sentences[index].characterCount : 0
                    start += Double(characters) * pace
                }
                return start
            }
            self.init(
                pieceID: piece.pieceID, configID: piece.configID, voiceName: piece.fingerprint.voice,
                fingerprint: piece.fingerprint, isArriving: true, entryStarts: starts,
                entryPoints: starts.indices.map { $0 == 0 })
        }
    }

    /// The speed a fingerprint's audio is made at (see `speed`).
    static func speed(of fingerprint: VoiceFingerprint) -> Double {
        guard let text = fingerprint.serverRate, let value = Double(text), value.isFinite, value > 0 else {
            return PlaybackRate.normal
        }
        return value
    }

    /// A fallback's stored piece (`ChapterAudio.fallbacks`), labeled by the fallback's own
    /// record of its voice: a download's config may no longer be in the roster.
    init(stored piece: StoredPiece, fallback: SourcedCoverage) {
        self.init(stored: piece, configID: fallback.configID, entryDurations: fallback.coverage.entryDurations(ofPiece: piece.id))
        self.fallback = FallbackAudioLabel(origin: fallback.origin, voiceName: fallback.voiceName, speed: fallback.speed)
    }

    /// The layout of `pieceID` in `audio`, stored or arriving; nil when the chapter has no
    /// such piece any more. With `asFallback` (a fallback's item) the fallbacks are looked
    /// in first, so the item stays one while its fallback lists the piece; current audio is
    /// never relabeled a fallback.
    init?(pieceID: UUID, in audio: ChapterAudio, asFallback: Bool = false) {
        if asFallback, let found = Self.fallbackPiece(pieceID, in: audio) {
            self.init(stored: found.piece, fallback: found.fallback)
            return
        }
        for voice in audio.voices {
            if let piece = voice.coverage.pieces.first(where: { $0.id == pieceID }) {
                self.init(stored: piece, configID: voice.configID, entryDurations: voice.coverage.entryDurations(ofPiece: piece.id))
                return
            }
        }
        guard let piece = audio.arriving.first(where: { $0.pieceID == pieceID }) else { return nil }
        self.init(arriving: piece, sentences: audio.sentences)
    }

    /// The stored piece `pieceID` of a fallback listed in `audio`, with its fallback.
    private static func fallbackPiece(_ pieceID: UUID, in audio: ChapterAudio) -> (piece: StoredPiece, fallback: SourcedCoverage)? {
        for fallback in audio.fallbacks {
            if let piece = fallback.coverage.pieces.first(where: { $0.id == pieceID }) { return (piece, fallback) }
        }
        return nil
    }

    private static func points(_ offsets: [StoredPiece.SentenceOffset]) -> [Bool] {
        offsets.enumerated().map { $0.offset == 0 || $0.element.isEntryPoint }
    }
}

/// How one render item plays a run of a piece: the entries it plays, the chapter sentences
/// they speak, and where it starts and stops on the piece's timeline.
struct CloudItemPlan: Sendable, Equatable {
    /// The entry the item starts with.
    var firstEntry: Int
    /// The chapter sentences it speaks, one per entry from `firstEntry`, in audio order.
    var sentences: [Int]
    var startSample: Int
    var endSample: Int?
    var fadeInSamples: Int
    /// Its last sentence is the last of a spoken chapter title: the title pause follows.
    var endsTitle: Bool
}

/// Turns "play sentence N from this piece" into a `CloudItemPlan` (PLAN 6.4 rule 3, 6.11,
/// `JoinPolicy`). Pure; the coordinator calls it for every cloud item it queues and to ask
/// whether a sentence can be switched to while the on-device voice speaks.
enum CloudItemPlanner {
    /// Where an item may begin on its piece (PLAN 6.4 rule 3, 6.7 hand-off steps 3 and 4).
    enum Entry: Sendable, Equatable {
        /// A fresh start (an open, a seek, a tap, a step, a resume that says the interrupted
        /// sentence again), or current audio following current audio: at the entry point the
        /// skip unit of the sentence asked for begins with, backing up to it.
        case unitStart
        /// Taking over from another source in continuous listening (current audio after a
        /// fallback's, a fallback's after anything): exactly at the sentence asked for, at an
        /// entry point (`PieceLayout.entryPoints`, an estimate `boundedUnits` promoted
        /// included), never backing up into what was heard.
        case entryPoint
        /// The hand-back rule (decision 83): after the on-device voice, or after the wait of
        /// a hand-off the network caused, exactly at the sentence asked for and only where it
        /// is the piece's first sentence or a pause the aligner detected
        /// (`PieceLayout.detectedEntryPoints`; in a response still arriving, in the audio
        /// that has arrived). An estimate can start inside a word, or say again part of a
        /// sentence that was just heard, so it is never where cloud audio comes back after
        /// the network made the player hand off.
        case detectedPause
    }

    struct Input {
        /// The chapter's sentences as `ChapterAudio` has them.
        var sentences: [TTSSentence]
        var layout: PieceLayout
        /// The piece entry of the sentence asked for.
        var entryIndex: Int
        /// The chapter sentences from the one asked for on that the piece serves in audio
        /// order, one per entry from `entryIndex`.
        var runSentences: [Int]
        /// `PieceRecord.speechStart`, `.speechEnd`.
        var speechStart: TimeInterval?
        var speechEnd: TimeInterval?
        /// Where the item may begin (`Entry`).
        var entry: Entry
        /// The item follows a cloud item without a seek or a title pause in between: a join
        /// of two pieces, whose padding `JoinPolicy` trims inside a paragraph. Not after an
        /// on-device sentence, which has no padding to make up for.
        var followsCloudPiece: Bool
        /// The last sentence of the chapter title when the title is spoken.
        var lastTitleSentence: Int?
    }

    /// A fresh start (`Entry.unitStart`) inside a response still arriving, at a sentence
    /// the arrived audio has neither confirmed nor passed (no entry point at or after it is
    /// confirmed yet): playback waits until the stream reaches it, instead of backing up to
    /// the arrival edge and playing earlier text (decision 85, the owner: "do not stop the
    /// download and just let user wait"). Once an entry at or after it is confirmed, `plan`
    /// enters as for stored audio: there, or at the start of its unit. The piece start is
    /// always an entry point.
    static func awaitsArrival(_ input: Input) -> Bool {
        let layout = input.layout
        guard layout.isArriving, input.entry == .unitStart, input.entryIndex > 0,
              input.entryIndex < layout.entryCount else { return false }
        return !layout.entryPoints[input.entryIndex...].contains(true)
    }

    static func plan(_ input: Input) -> CloudItemPlan? {
        let layout = input.layout
        guard !input.runSentences.isEmpty, input.entryIndex >= 0,
              input.entryIndex + input.runSentences.count <= layout.entryCount else { return nil }
        var first = input.entryIndex
        var sentences = input.runSentences
        switch input.entry {
        case .detectedPause:
            guard layout.detectedEntryPoints[first] else { return nil }
        case .entryPoint:
            guard layout.entryPoints[first] else { return nil }
        case .unitStart:
            var probe = sentences[0] - 1
            while first > 0, !layout.entryPoints[first] {
                guard let previous = spoken(before: probe, in: input.sentences) else { break }
                sentences.insert(previous, at: 0)
                probe = previous - 1
                first -= 1
            }
            guard layout.entryPoints[first] else { return nil }
        }

        // A spoken title is followed by a pause of its own: the item ends with the title
        // when the body that follows starts at a pause the aligner detected. Not at an
        // estimate (`boundedUnits`): there the title pause could fall inside a word.
        var endsTitle = false
        var cut: Int?
        if let title = input.lastTitleSentence, let position = sentences.firstIndex(of: title) {
            if position == sentences.count - 1 {
                endsTitle = true
            } else if layout.detectedEntryPoints[first + position + 1] {
                sentences.removeSubrange((position + 1)...)
                endsTitle = true
                cut = first + position + 1
            }
        }

        var startSample = 0
        var fadeInSamples = 0
        if first > 0 {
            startSample = CanonicalAudio.sampleCount(forSeconds: layout.entryStarts[first])
            fadeInSamples = CanonicalAudio.sampleCount(forSeconds: JoinPolicy.entryFadeInSeconds)
        } else if input.followsCloudPiece, let speechStart = input.speechStart,
                  sharesParagraph(sentences[0], withSpokenBefore: true, in: input.sentences) {
            startSample = CanonicalAudio.sampleCount(forSeconds: speechStart - JoinPolicy.keptLeadSilenceSeconds)
        }

        let lastEntry = first + sentences.count - 1
        var endSample: Int?
        if let cut {
            endSample = CanonicalAudio.sampleCount(forSeconds: layout.entryStarts[cut])
        } else if lastEntry + 1 < layout.entryCount {
            // The piece goes on with audio this run does not play.
            endSample = CanonicalAudio.sampleCount(forSeconds: layout.entryStarts[lastEntry + 1])
        } else if !endsTitle, let speechEnd = input.speechEnd, let last = sentences.last,
                  sharesParagraph(last, withSpokenBefore: false, in: input.sentences),
                  !endsWithSentencePause(last, in: input.sentences) {
            endSample = CanonicalAudio.sampleCount(forSeconds: speechEnd + JoinPolicy.keptTrailingSilenceSeconds)
        }
        if let end = endSample, end <= startSample { endSample = nil }
        return CloudItemPlan(
            firstEntry: first, sentences: sentences, startSample: startSample, endSample: endSample,
            fadeInSamples: fadeInSamples, endsTitle: endsTitle)
    }

    /// The spoken sentences from `index` on, `count` of them: the sentences a stored run of
    /// `CoverageMap.Location.runLength` serves.
    static func spokenRun(from index: Int, count: Int, in sentences: [TTSSentence]) -> [Int] {
        var run: [Int] = []
        var cursor = index
        while run.count < count, cursor < sentences.count {
            if !sentences[cursor].isSkipped { run.append(cursor) }
            cursor += 1
        }
        return run
    }

    /// The index within `plan.sentences` of the first sentence of the unit playing at
    /// `seconds` (`PieceLayout.beginsUnit`): the last unit that has started.
    static func runIndex(atSeconds seconds: TimeInterval, plan: CloudItemPlan, layout: PieceLayout) -> Int {
        var index = 0
        for offset in plan.sentences.indices.dropFirst() {
            let entry = plan.firstEntry + offset
            guard entry < layout.entryCount, layout.entryStarts[entry] <= seconds + boundaryToleranceSeconds else { break }
            if layout.beginsUnit(at: entry) { index = offset }
        }
        return index
    }

    /// The index within `plan.sentences` of the first sentence of the unit after the one
    /// that begins at `runIndex`; nil when that unit lasts to the end of the item.
    static func nextUnitIndex(after runIndex: Int, plan: CloudItemPlan, layout: PieceLayout) -> Int? {
        var offset = runIndex + 1
        while offset < plan.sentences.count {
            let entry = plan.firstEntry + offset
            guard entry < layout.entryCount else { return nil }
            if layout.beginsUnit(at: entry) { return offset }
            offset += 1
        }
        return nil
    }

    /// Positions are read when a boundary is due; one read a hair early still counts.
    static let boundaryToleranceSeconds: TimeInterval = 0.01

    private static func spoken(before index: Int, in sentences: [TTSSentence]) -> Int? {
        var cursor = min(index, sentences.count - 1)
        while cursor >= 0 {
            if !sentences[cursor].isSkipped { return cursor }
            cursor -= 1
        }
        return nil
    }

    private static func spoken(after index: Int, in sentences: [TTSSentence]) -> Int? {
        var cursor = index + 1
        while cursor < sentences.count {
            if !sentences[cursor].isSkipped { return cursor }
            cursor += 1
        }
        return nil
    }

    /// The voice makes its sentence pause after `index`: its TTS text ends with
    /// sentence-final punctuation (`AlignmentSentence`, the aligner's reading of it).
    private static func endsWithSentencePause(_ index: Int, in sentences: [TTSSentence]) -> Bool {
        sentences.indices.contains(index)
            && AlignmentSentence(ttsText: sentences[index].ttsText).endsWithSentenceFinalPunctuation
    }

    /// The spoken sentence next to `index` (before it, or after it) is in the same
    /// paragraph: a join there is "inside a paragraph" (PLAN 6.4, `JoinPolicy`).
    private static func sharesParagraph(_ index: Int, withSpokenBefore before: Bool, in sentences: [TTSSentence]) -> Bool {
        guard sentences.indices.contains(index),
              let neighbor = before ? spoken(before: index - 1, in: sentences) : spoken(after: index, in: sentences)
        else { return false }
        return sentences[neighbor].sentence.paragraphIndex == sentences[index].sentence.paragraphIndex
    }
}
