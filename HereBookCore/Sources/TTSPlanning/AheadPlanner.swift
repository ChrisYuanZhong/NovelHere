import CoreModel
import Foundation

/// How urgent a planned request is. The caller maps it to its limiter's classes (PLAN 6.5).
public enum PlanningPriority: Sendable, Hashable, CaseIterable {
    /// Audio must start: a seek or cold start into a hole, or a buffer that has run out.
    case interactive
    /// The first 5 minutes ahead of the playhead.
    case playback
    /// The far part of the ahead buffer, buffering jobs, up-front back-fill.
    case download
}

/// Decides the next synthesis request for one chapter and voice (PLAN 6.2, 6.3). Pure: the
/// same inputs give the same answer, and nothing is remembered between calls. One request is
/// returned at a time; the caller sends it, adds its range to `inFlight` and asks again.
///
/// Seek, cold start and voice switch — "buy in proportion to how long you stay":
/// 1. At once (after `SeekDebouncer` lets the request through): one piece worth about 12 s of
///    listening at the current speed, starting exactly at the target sentence. It is made of
///    whole sentences up to that size; only when that leaves it under half (a short sentence
///    in front of a long one) does it take the long sentence too.
/// 2. Nothing more until playback has run 3 s at the new place. Then a second piece of at
///    most 150–300 characters (150 at 1x, 300 from 2x), sized so that its expected latency
///    fits inside the audio already queued minus a 2 s margin.
/// 3. After that the ahead target is 4 × the time stayed, until it reaches the 5-minute
///    figure at about 75 s. A piece bought on the way is worth at most half the target.
/// 4. Then the normal rules: the first 5 minutes at playback priority and the user's request
///    size, the rest of the ahead setting at download priority.
///
/// For every stage:
/// - Only holes are planned, and a range in flight counts as covered (PLAN 6.7 rule 5).
/// - `PlanningCaps` override sizes, the number of requests in flight and how far ahead is
///   bought, the first stages included (PLAN 6.7 rule 3).
/// - When less audio is queued than a first piece takes to arrive plus the 2 s margin, the
///   next piece is a first piece again, whatever the stage: audio must start.
/// - Sentences in `Demand.excluded` are never planned for this voice: a silent 200 is
///   "never re-sent to the same voice", and a piece rejected twice is handed on (PLAN 6.7).
///
/// `caps` has no default in `next`, `nextBufferingPiece` and `backfill`: what `CloudGate`
/// allows comes with its permit (`TextPermit.planningCaps`), and a call that left it out
/// would plan user-size pieces during trouble. `.none` is for tests and for callers that
/// plan with no gate at all.
public struct AheadPlanner: Sendable, Hashable {
    public var policy: BufferPolicy
    /// "每次请求字数", clamped to its range.
    public var requestSize: Int
    public var latency: LatencyModel
    /// Estimates the audio of requests in flight.
    public var audio: AudioLengthModel

    public init(
        policy: BufferPolicy = BufferPolicy(),
        requestSize: Int = PiecePlanner.defaultRequestSize,
        latency: LatencyModel = .seed,
        audio: AudioLengthModel? = nil
    ) {
        self.policy = policy
        self.requestSize = RequestSize.clamped(requestSize)
        self.latency = latency
        self.audio = audio ?? AudioLengthModel(perCharacter: policy.secondsPerCharacter, perRequest: 0)
    }

    /// Where playback is and what is already on its way.
    public struct Demand: Sendable, Hashable {
        /// The sentence playback is in or needs next (the seek target, the buffer frontier's
        /// chapter start when planning a following chapter).
        public var playheadSentence: Int
        /// Audio seconds at 1x of `playheadSentence` that have already been played.
        public var playheadAudioOffset: TimeInterval
        /// Listening seconds played since the last seek, cold start or voice switch; 0 until
        /// audio starts. Nil when playback has long settled (same as a large number).
        public var stayedSeconds: TimeInterval?
        /// Sentence ranges of this chapter and voice that are in flight, from any planner.
        public var inFlight: [Range<Int>]
        /// Playback-class requests (interactive included) in flight for this config.
        public var playbackRequestsInFlight: Int
        /// Download-class requests in flight for this config.
        public var downloadRequestsInFlight: Int
        /// Whether audio is being played (cloud or on-device); limits downloads to 1 in flight.
        public var isAudioPlaying: Bool
        /// Listening seconds already stored or in flight between the playhead and
        /// `playheadSentence`, when this chapter is not the one being played (the caller
        /// continues into the next chapter with `playheadSentence` 0).
        public var aheadSecondsBefore: TimeInterval
        /// Sentence ranges of this chapter that must not be requested from this voice
        /// (PLAN 6.7): the text of a response that came back silent ("never re-sent to the
        /// same voice"), and of a piece that was rejected again after being re-sanitized
        /// once ("mark that range for the next config so the queue is never blocked").
        /// The planner treats them as not-a-hole and plans around them; playback hands
        /// them to the next config or the on-device voice, so they count as audio ahead
        /// with their estimated length.
        public var excluded: [Range<Int>]
        /// Seeks keep coming (`SeekDebouncer.seeksKeepComing`): the first piece is then
        /// worth at most `SeekBuyingDefaults.rapidFirstPieceCharacters`, so that a run of
        /// seeks at high speed stays inside PLAN 12's figure.
        public var seeksKeepComing: Bool

        public init(
            playheadSentence: Int,
            playheadAudioOffset: TimeInterval = 0,
            stayedSeconds: TimeInterval? = nil,
            inFlight: [Range<Int>] = [],
            playbackRequestsInFlight: Int = 0,
            downloadRequestsInFlight: Int = 0,
            isAudioPlaying: Bool = true,
            aheadSecondsBefore: TimeInterval = 0,
            excluded: [Range<Int>] = [],
            seeksKeepComing: Bool = false
        ) {
            self.playheadSentence = playheadSentence
            self.playheadAudioOffset = playheadAudioOffset
            self.stayedSeconds = stayedSeconds
            self.inFlight = inFlight
            self.playbackRequestsInFlight = playbackRequestsInFlight
            self.downloadRequestsInFlight = downloadRequestsInFlight
            self.isAudioPlaying = isAudioPlaying
            self.aheadSecondsBefore = aheadSecondsBefore
            self.excluded = excluded
            self.seeksKeepComing = seeksKeepComing
        }
    }

    /// Audio ahead of the playhead, in listening seconds at the current speed.
    public struct Levels: Sendable, Hashable {
        /// Contiguous stored audio: what the thresholds of PLAN 6.3 are measured against.
        public var storedAheadSeconds: TimeInterval
        /// Stored audio plus requests in flight, up to the first sentence nobody has asked for.
        public var plannedAheadSeconds: TimeInterval
        /// That sentence: where the next request starts. Nil when the rest of the chapter is
        /// stored or in flight.
        public var frontier: Int?
    }

    public enum WaitReason: Sendable, Hashable {
        /// Enough is stored or in flight for now (in the first 3 s at a new place: the first
        /// piece is all that is bought).
        case enoughAhead
        /// The rest of the chapter (or of the job's range) is stored or in flight. The caller
        /// may go on in the next chapter with `aheadSecondsBefore` set to this value.
        case rangeCovered(plannedAheadSeconds: TimeInterval)
        /// As many requests are in flight as PLAN 6.3 or the caller's cap allows.
        case inFlightLimit
        /// The request would be download class and `PlanningCaps.allowsDownloads` is false.
        case downloadsPaused
        /// A full piece does not fit under `PlanningCaps.maxAheadSeconds` yet; for a
        /// buffering job: the cap is set at all (a lower config buys for playback only).
        case aheadCapReached
        /// Back-fill only: neither "上一句" was pressed nor does the behind setting ask for it.
        case notWanted
    }

    public enum Decision: Sendable, Hashable {
        case request(PlannedPiece, PlanningPriority)
        case wait(WaitReason)

        public var piece: PlannedPiece? {
            if case .request(let piece, _) = self { return piece }
            return nil
        }
    }

    // MARK: - Playback and far-ahead

    /// Stored and planned audio ahead of the playhead. Skipped sentences count as covered;
    /// a sentence in flight counts with its estimated length.
    public func levels(coverage: CoverageMap, demand: Demand) -> Levels {
        let sentences = coverage.sentences
        var storedAudio: TimeInterval = 0
        var plannedAudio: TimeInterval = 0
        var storedRunOpen = true
        var frontier: Int?
        var lastFlight: Int?
        var index = max(demand.playheadSentence, 0)
        while index < sentences.count {
            defer { index += 1 }
            let sentence = sentences[index]
            if sentence.isSkipped { continue }
            if let duration = coverage.duration(ofSentence: index) {
                plannedAudio += duration
                if storedRunOpen { storedAudio += duration }
            } else if demand.excluded.contains(where: { $0.contains(index) }) {
                // Spoken by the next config or the on-device voice: audio ahead, not a hole.
                let duration = Double(sentence.characterCount) * audio.perCharacter
                plannedAudio += duration
                if storedRunOpen { storedAudio += duration }
            } else if let flight = demand.inFlight.firstIndex(where: { $0.contains(index) }) {
                storedRunOpen = false
                plannedAudio += Double(sentence.characterCount) * audio.perCharacter
                if flight != lastFlight {
                    plannedAudio += audio.perRequest
                    lastFlight = flight
                }
            } else {
                frontier = index
                break
            }
        }
        let played = max(demand.playheadAudioOffset, 0)
        let before = max(demand.aheadSecondsBefore, 0)
        return Levels(
            storedAheadSeconds: before + policy.listeningSeconds(forAudioSeconds: max(storedAudio - played, 0)),
            plannedAheadSeconds: before + policy.listeningSeconds(forAudioSeconds: max(plannedAudio - played, 0)),
            frontier: frontier
        )
    }

    /// The next request for the listener in this chapter, or why there is none right now.
    ///
    /// The piece starts at the first sentence at or after the playhead that is neither stored
    /// nor in flight, and never reaches into stored or in-flight text. See the type's
    /// description for sizes. Requests in flight: PLAN 6.3's numbers
    /// (`BufferPolicy.maxPlaybackRequestsInFlight`, `maxBufferingRequestsInFlight`) under
    /// `caps.maxRequestsInFlight`.
    ///
    /// With `caps.maxAheadSeconds` set, a piece is requested only when all of it fits under
    /// the cap, so the cap is never exceeded and requests stay full-sized; below `lowWater`
    /// a smaller piece that fits is requested instead of waiting.
    public func next(coverage: CoverageMap, demand: Demand, caps: PlanningCaps) -> Decision {
        let levels = levels(coverage: coverage, demand: demand)
        guard let frontier = levels.frontier else {
            return .wait(.rangeCovered(plannedAheadSeconds: levels.plannedAheadSeconds))
        }
        let run = max(demand.stayedSeconds ?? .infinity, 0)
        let planned = levels.plannedAheadSeconds
        guard let priority = stage(
            levels: levels, frontier: frontier, coverage: coverage, run: run, caps: caps, rapid: demand.seeksKeepComing
        ) else {
            return .wait(.enoughAhead)
        }
        var limit: Int
        switch priority {
        case .interactive:
            limit = firstPieceLimit(caps, rapid: demand.seeksKeepComing)
        case .playback:
            let staged = policy.rampPieceCharacters(playbackRunSeconds: run) ?? requestSize
            let fits = latency.maxCharacters(within: planned - PiecePlanner.arrivalMargin)
            limit = caps.pieceLimit(min(staged, requestSize, max(fits, 1)))
        case .download:
            limit = caps.pieceLimit(requestSize)
        }

        if let cap = caps.maxAheadSeconds, priority != .interactive {
            let overhead = policy.listeningSeconds(forAudioSeconds: audio.perRequest)
            let room = policy.characters(forListeningSeconds: cap - planned - overhead)
            if room < limit {
                guard planned < BufferPolicy.lowWater else { return .wait(.aheadCapReached) }
                limit = max(room, 1)
            }
        }

        let inFlight = demand.playbackRequestsInFlight + demand.downloadRequestsInFlight
        if let cap = caps.maxRequestsInFlight, inFlight >= cap { return .wait(.inFlightLimit) }
        switch priority {
        case .interactive, .playback:
            let allowed = policy.maxPlaybackRequestsInFlight(
                bufferedSeconds: levels.storedAheadSeconds,
                playbackRunSeconds: run,
                hasInteractiveRequest: priority == .interactive,
                callerCap: caps.maxRequestsInFlight,
                maxAheadSeconds: caps.maxAheadSeconds
            )
            guard demand.playbackRequestsInFlight < allowed else { return .wait(.inFlightLimit) }
        case .download:
            guard caps.allowsDownloads else { return .wait(.downloadsPaused) }
            let allowed = BufferPolicy.maxBufferingRequestsInFlight(
                isAudioPlaying: demand.isAudioPlaying, callerCap: caps.maxRequestsInFlight)
            guard demand.downloadRequestsInFlight < allowed else { return .wait(.inFlightLimit) }
        }

        guard let hole = coverage.firstHole(
                in: frontier..<coverage.sentences.count, inFlight: demand.inFlight + demand.excluded, maxCharacters: limit),
              let piece = planner(for: coverage).firstPiece(
                in: hole, maxCharacters: limit, prefersParagraphEnd: priority != .interactive,
                minimumCharacters: priority == .interactive ? firstPieceMinimum(limit) : 0,
                hardLimit: caps.pieceLimit(requestSize))
        else {
            return .wait(.rangeCovered(plannedAheadSeconds: planned))
        }
        return .request(piece, priority)
    }

    /// The class of the request `next` would plan if nothing were in its way (requests in
    /// flight, paused downloads), or nil when enough is stored or in flight for now.
    ///
    /// The caller uses it to tell `CloudGate` what audio is needed before it has a permit:
    /// nil or `.download` means the buffer playback itself needs is at its target, and
    /// `.download` means the far part of the ahead buffer is still wanted. The purpose of
    /// the permit to ask for follows from it (interactive, playback, buffering).
    /// Only `caps.maxAheadSeconds` and the size caps are read.
    public func wantedPriority(coverage: CoverageMap, demand: Demand, caps: PlanningCaps = .none) -> PlanningPriority? {
        let levels = levels(coverage: coverage, demand: demand)
        guard let frontier = levels.frontier else { return nil }
        let run = max(demand.stayedSeconds ?? .infinity, 0)
        return stage(
            levels: levels, frontier: frontier, coverage: coverage, run: run, caps: caps, rapid: demand.seeksKeepComing)
    }

    /// Which stage of PLAN 6.2 / 6.3 the next request belongs to; nil = nothing is wanted now.
    private func stage(
        levels: Levels, frontier: Int, coverage: CoverageMap, run: TimeInterval, caps: PlanningCaps, rapid: Bool
    ) -> PlanningPriority? {
        let planned = levels.plannedAheadSeconds
        let wanted = policy.wantedAheadSeconds(playbackRunSeconds: run, maxAheadSeconds: caps.maxAheadSeconds)
        // A first piece is at least the sentence at the frontier, however long that is.
        let startCharacters = max(firstPieceLimit(caps, rapid: rapid), coverage.sentences[frontier].characterCount)
        let startThreshold = PiecePlanner.arrivalMargin + latency.expectedFinish(characters: startCharacters)
        if planned < startThreshold { return .interactive }
        if run < SeekBuyingDefaults.secondPieceAfterSeconds { return nil }
        if planned < min(wanted, policy.nearTargetSeconds) { return .playback }
        return planned < wanted ? .download : nil
    }

    /// Size limit of a first piece: about 12 s of listening, under the request size and the
    /// caps; while seeks keep coming, no more than `rapidFirstPieceCharacters`.
    private func firstPieceLimit(_ caps: PlanningCaps, rapid: Bool = false) -> Int {
        var limit = min(policy.firstPieceCharacters, requestSize)
        if rapid { limit = min(limit, SeekBuyingDefaults.rapidFirstPieceCharacters) }
        return caps.pieceLimit(limit)
    }

    // MARK: - Buffering jobs

    /// The next request of a buffering job (PLAN 9) in `range` of this chapter: the first
    /// hole that is neither stored nor in flight, at the user's request size under the caps.
    /// At most 2 such requests are in flight, 1 while audio is playing, none when
    /// `caps.allowsDownloads` is false (PLAN 6.5, 6.7 "Buffering jobs").
    ///
    /// None either while `caps.maxAheadSeconds` is set (`.wait(.aheadCapReached)`): that
    /// cap means this config stands in for a higher one that is only rate-limited, and it
    /// then buys about 2 minutes ahead of the playhead and nothing else (PLAN 6.7, 9). The
    /// gate does not issue a buffering permit in that state; this is the planner's own
    /// refusal, for a caller that got it wrong.
    ///
    /// - `excluded`: sentence ranges that must not be requested from this voice (see
    ///   `Demand.excluded`); the job leaves them out.
    /// - `downloadRequestsInFlight`: download-class requests in flight for this config,
    ///   those of the far-ahead buffer included.
    /// - `otherRequestsInFlight`: playback-class requests in flight; they count towards
    ///   `caps.maxRequestsInFlight` only.
    public func nextBufferingPiece(
        coverage: CoverageMap,
        range: Range<Int>,
        inFlight: [Range<Int>] = [],
        excluded: [Range<Int>] = [],
        downloadRequestsInFlight: Int = 0,
        otherRequestsInFlight: Int = 0,
        isAudioPlaying: Bool,
        caps: PlanningCaps
    ) -> Decision {
        let limit = caps.pieceLimit(requestSize)
        guard let hole = coverage.firstHole(in: range, inFlight: inFlight + excluded, maxCharacters: limit) else {
            return .wait(.rangeCovered(plannedAheadSeconds: 0))
        }
        guard caps.allowsDownloads else { return .wait(.downloadsPaused) }
        guard caps.maxAheadSeconds == nil else { return .wait(.aheadCapReached) }
        if let cap = caps.maxRequestsInFlight, downloadRequestsInFlight + otherRequestsInFlight >= cap {
            return .wait(.inFlightLimit)
        }
        let allowed = BufferPolicy.maxBufferingRequestsInFlight(
            isAudioPlaying: isAudioPlaying, callerCap: caps.maxRequestsInFlight)
        guard downloadRequestsInFlight < allowed else { return .wait(.inFlightLimit) }
        guard let piece = planner(for: coverage).firstPiece(in: hole, maxCharacters: limit) else {
            return .wait(.rangeCovered(plannedAheadSeconds: 0))
        }
        return .request(piece, .download)
    }

    // MARK: - Back-fill

    /// Back-fill on demand (PLAN 6.2): the sentences before a seek point are requested only
    /// when "上一句" is first pressed there, or without a press when the behind setting is
    /// 本章 or 全部保留. Nothing is back-filled on a timer.
    ///
    /// - `previousSentencePressed`: the listener asked for the sentence before `seekSentence`.
    ///   The piece is then interactive.
    /// - Without a press, and with a behind setting that keeps the chapter: the piece is
    ///   download class and is due once playback has stayed 3 s at the new place, so that a
    ///   seek abandoned at once costs the first piece only. It needs `caps.allowsDownloads`.
    ///
    /// The piece is the run of sentences that ends just before `seekSentence`: as many whole
    /// sentences as fit a first piece (about 12 s of listening, under the caps), at least one,
    /// stopping at the chapter start and at the first sentence that is stored or in flight.
    /// `.wait(.rangeCovered)` when the sentence before the seek point needs no request.
    /// Pass excluded ranges (`Demand.excluded`) together with `inFlight`: neither is requested.
    public func backfill(
        coverage: CoverageMap,
        before seekSentence: Int,
        previousSentencePressed: Bool,
        stayedSeconds: TimeInterval? = nil,
        inFlight: [Range<Int>] = [],
        caps: PlanningCaps
    ) -> Decision {
        let upFront = policy.settings.behind.backfillsUpFront
        guard previousSentencePressed || upFront else { return .wait(.notWanted) }
        if !previousSentencePressed {
            guard (stayedSeconds ?? .infinity) >= SeekBuyingDefaults.secondPieceAfterSeconds else {
                return .wait(.enoughAhead)
            }
            guard caps.allowsDownloads else { return .wait(.downloadsPaused) }
        }
        let sentences = coverage.sentences
        let end = min(max(seekSentence, 0), sentences.count)
        let limit = firstPieceLimit(caps)
        var start: Int?
        var count = 0
        var index = end - 1
        while index >= 0 {
            defer { index -= 1 }
            let sentence = sentences[index]
            if sentence.isSkipped { continue }
            guard coverage.needsRequest(index, inFlight: inFlight) else { break }
            if start != nil, count + sentence.characterCount > limit { break }
            count += sentence.characterCount
            start = index
        }
        guard let start else { return .wait(.rangeCovered(plannedAheadSeconds: 0)) }
        let piece = planner(for: coverage).makePiece(start..<end, sizeLimit: limit)
        return .request(piece, previousSentencePressed ? .interactive : .download)
    }

    /// Characters a first piece of size `limit` must hold before it may stop under the limit.
    private func firstPieceMinimum(_ limit: Int) -> Int {
        Int((Double(limit) * SeekBuyingDefaults.firstPieceMinimumShare).rounded(.up))
    }

    private func planner(for coverage: CoverageMap) -> PiecePlanner {
        PiecePlanner(
            sentences: coverage.sentences, requestSize: requestSize, secondsPerCharacter: policy.secondsPerCharacter)
    }
}

extension BufferSettings.Behind {
    /// PLAN 6.2: with 本章 or 全部保留 the sentences before a seek point are bought without
    /// waiting for "上一句"; with a minutes setting only on demand.
    public var backfillsUpFront: Bool {
        switch self {
        case .chapter, .keepAll: true
        case .audioMinutes: false
        }
    }
}
