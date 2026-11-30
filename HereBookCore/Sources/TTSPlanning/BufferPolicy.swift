import CoreModel
import Foundation

/// The user's buffer settings (PLAN 6.3).
public struct BufferSettings: Sendable, Codable, Hashable {
    /// "向后保留": what stays stored behind the playhead.
    public enum Behind: Sendable, Codable, Hashable {
        /// Minutes of audio at 1x: 0, 5, 15 or 30.
        case audioMinutes(Int)
        /// Everything in the playhead's chapter.
        case chapter
        /// Nothing behind the playhead is evicted by the behind rule. (Pinning what was heard,
        /// so the size cap spares it too, is done by the caller when a piece is played.)
        case keepAll
    }

    public static let aheadMinuteOptions = [2, 5, 10, 20, 30, 60]
    public static let behindMinuteOptions = [0, 5, 15, 30]

    /// "向前缓冲": minutes of listening at the current speed.
    public var aheadMinutes: Int
    public var behind: Behind
    /// Cap for unpinned audio, in bytes.
    public var sizeCapBytes: Int64
    /// Audio seconds (1x) from each book's resume position that are never evicted.
    public var resumeReserveSeconds: TimeInterval

    public init(
        aheadMinutes: Int = 10,
        behind: Behind = .audioMinutes(15),
        sizeCapBytes: Int64 = 500_000_000,
        resumeReserveSeconds: TimeInterval = 180
    ) {
        self.aheadMinutes = aheadMinutes
        self.behind = behind
        self.sizeCapBytes = sizeCapBytes
        self.resumeReserveSeconds = resumeReserveSeconds
    }
}

/// Buffer arithmetic and retention rules (PLAN 6.1, 6.3). Pure; times called "listening" are
/// wall-clock seconds at the current speed, times called "audio" are seconds at 1x.
///
/// Speed is a synthesis setting (design-2 §1.7): stored audio is already at the listening
/// speed, so a stored second is a listening second. Callers build the policy with
/// `speed` 1 and `secondsPerCharacter` the pace at the speed (the rate-aware fingerprint's
/// measured pace, else the voice's 1x pace ÷ speed, else the seed ÷ speed). The wanted
/// ahead window of retention is `aheadTargetSeconds` of stored audio whatever `speed` says.
public struct BufferPolicy: Sendable, Hashable {
    /// About 280 汉字 per minute at 1x; replaced by the value calibrated for the voice.
    public static let defaultSecondsPerCharacter = 0.214
    /// The part of the ahead buffer fetched at playback priority: the first 5 minutes.
    public static let nearSeconds: TimeInterval = SeekBuyingDefaults.rampTargetSeconds
    /// Playback must have run this long after a seek or cold start before the far part is wanted.
    public static let settleSeconds: TimeInterval = SeekBuyingDefaults.settleSeconds
    public static let lowWater = BufferThresholds.lowWaterSeconds
    public static let urgent = BufferThresholds.urgentSeconds
    /// A deficit above this allows a second playback request.
    public static let refillDeficit = BufferThresholds.refillDeficitSeconds
    public static let lowDataAheadMinutes = 5

    public enum Level: Sendable, Hashable {
        /// Below `urgent`.
        case urgent
        /// Below `lowWater`.
        case low
        case normal
    }

    public var settings: BufferSettings
    /// Playback speed, 1 = normal. 1 since speed became a synthesis setting (see above);
    /// another value only scales the character figures.
    public var speed: Double
    /// Audio seconds per character at 1x.
    public var secondsPerCharacter: Double
    public var isLowDataMode: Bool
    /// The voice's first request size (design-2 §2.1, "First Request", 50–500, default
    /// 100): the size of a first piece after a seek or a cold start, and of any piece
    /// bought because audio must start. It replaces build 1's "about 12 s of listening".
    public var firstRequestCharacters: Int
    /// The whole ahead buffer in listening seconds instead of the "向前缓冲" minutes: the
    /// DEBUG `-HBAheadTargetOverride` of the live runs (design-2 §2.5), which keeps the
    /// buffering after a ladder from buying toward ten minutes. Nil in Release builds.
    public var aheadTargetOverrideSeconds: TimeInterval?

    public init(
        settings: BufferSettings = BufferSettings(),
        speed: Double = 1,
        secondsPerCharacter: Double = BufferPolicy.defaultSecondsPerCharacter,
        isLowDataMode: Bool = false,
        firstRequestCharacters: Int = FirstRequestSize.defaultCharacters,
        aheadTargetOverrideSeconds: TimeInterval? = nil
    ) {
        self.settings = settings
        self.speed = speed > 0 ? speed : 1
        self.secondsPerCharacter = secondsPerCharacter > 0 ? secondsPerCharacter : Self.defaultSecondsPerCharacter
        self.isLowDataMode = isLowDataMode
        self.firstRequestCharacters = max(firstRequestCharacters, 1)
        self.aheadTargetOverrideSeconds = aheadTargetOverrideSeconds.map { $0.isFinite ? max($0, 0) : 0 }
    }

    // MARK: - Units

    /// Characters heard in `seconds` of listening: seconds × speed ÷ secondsPerCharacter.
    public func characters(forListeningSeconds seconds: TimeInterval) -> Int {
        Int((max(seconds, 0) * speed / secondsPerCharacter).rounded())
    }

    public func listeningSeconds(forCharacters characters: Int) -> TimeInterval {
        Double(max(characters, 0)) * secondsPerCharacter / speed
    }

    public func listeningSeconds(forAudioSeconds seconds: TimeInterval) -> TimeInterval {
        seconds / speed
    }

    // MARK: - Ahead targets

    /// The whole ahead buffer, in listening seconds (Low Data Mode limits it to 5 minutes).
    public var aheadTargetSeconds: TimeInterval {
        let lowDataSeconds = Double(Self.lowDataAheadMinutes) * 60
        if let override = aheadTargetOverrideSeconds {
            return isLowDataMode ? min(override, lowDataSeconds) : override
        }
        let minutes = isLowDataMode ? min(settings.aheadMinutes, Self.lowDataAheadMinutes) : settings.aheadMinutes
        return Double(max(minutes, 0)) * 60
    }

    /// The first 5 minutes: fetched at playback priority.
    public var nearTargetSeconds: TimeInterval { min(aheadTargetSeconds, Self.nearSeconds) }

    /// The rest: fetched at download priority.
    public var farTargetSeconds: TimeInterval { aheadTargetSeconds - nearTargetSeconds }

    public var aheadTargetCharacters: Int { characters(forListeningSeconds: aheadTargetSeconds) }
    public var nearTargetCharacters: Int { characters(forListeningSeconds: nearTargetSeconds) }
    public var farTargetCharacters: Int { aheadTargetCharacters - nearTargetCharacters }

    /// How far ahead of the playhead audio is wanted right now, in listening seconds
    /// (PLAN 6.2 "buy in proportion to how long you stay", PLAN 6.3).
    ///
    /// `playbackRunSeconds` is the listening time played since the last seek, cold start or
    /// voice switch.
    /// - Under 3 s: the first piece only (`firstPieceCharacters`, about 21 s at 1x).
    /// - From 3 s: 4 × the time stayed, never less than the first piece, until that
    ///   reaches the first-five-minutes figure (at about 75 s), and never beyond it before
    ///   playback has run for 60 s.
    /// - After that: the whole ahead setting; the part beyond 5 minutes is fetched at
    ///   download priority.
    /// - `maxAheadSeconds`: a cap from the caller (PLAN 6.7: a lower config playing while a
    ///   higher one is only rate-limited buys at most about 2 minutes ahead). Never exceeded.
    public func wantedAheadSeconds(
        playbackRunSeconds: TimeInterval, maxAheadSeconds: TimeInterval? = nil
    ) -> TimeInterval {
        let run = max(playbackRunSeconds, 0)
        let firstPiece = min(listeningSeconds(forCharacters: firstPieceCharacters), nearTargetSeconds)
        let wanted: TimeInterval
        if run < SeekBuyingDefaults.secondPieceAfterSeconds {
            wanted = firstPiece
        } else {
            let grown = SeekBuyingDefaults.aheadGrowthFactor * run
            if grown < nearTargetSeconds {
                wanted = max(grown, firstPiece)
            } else {
                wanted = run < Self.settleSeconds ? nearTargetSeconds : aheadTargetSeconds
            }
        }
        guard let cap = maxAheadSeconds else { return wanted }
        return min(wanted, max(cap, 0))
    }

    /// True while the ahead target is still growing with the time stayed.
    public func isInStayRamp(playbackRunSeconds: TimeInterval) -> Bool {
        SeekBuyingDefaults.aheadGrowthFactor * max(playbackRunSeconds, 0) < nearTargetSeconds
    }

    public func wantedAheadCharacters(
        playbackRunSeconds: TimeInterval, maxAheadSeconds: TimeInterval? = nil
    ) -> Int {
        characters(forListeningSeconds: wantedAheadSeconds(
            playbackRunSeconds: playbackRunSeconds, maxAheadSeconds: maxAheadSeconds))
    }

    /// Share of a monthly allowance that filling the whole ahead buffer once uses
    /// ("每次定位约使用 x% 月额度"). Chinese text is counted twice per character.
    public func aheadAllowanceShare(
        billablePerCharacter: Double = 2,
        monthlyAllowance: Int = ProviderLimitDefaults.monthlyAllowance
    ) -> Double {
        guard monthlyAllowance > 0 else { return 0 }
        return Double(aheadTargetCharacters) * billablePerCharacter / Double(monthlyAllowance)
    }

    // MARK: - Thresholds and concurrency

    /// `bufferedSeconds` is contiguous audio ahead of the playhead in listening seconds.
    public func level(bufferedSeconds: TimeInterval) -> Level {
        if bufferedSeconds < Self.urgent { return .urgent }
        return bufferedSeconds < Self.lowWater ? .low : .normal
    }

    /// Playback-class requests allowed in flight while the config is `healthy` (PLAN 6.3):
    /// 1 at steady state, 2 while below `lowWater` or more than 2 minutes short of what is
    /// wanted, plus 1 for an interactive request (seek / cold start).
    ///
    /// `callerCap` is the limit the health state allows: 1 in every state other than `healthy`
    /// (PLAN 6.7 rule 3). It overrides all of the above, the interactive request and the
    /// cold-start ramp included. `bufferedSeconds` is stored audio ahead of the playhead in
    /// listening seconds.
    public func maxPlaybackRequestsInFlight(
        bufferedSeconds: TimeInterval,
        playbackRunSeconds: TimeInterval,
        hasInteractiveRequest: Bool = false,
        callerCap: Int? = nil,
        maxAheadSeconds: TimeInterval? = nil
    ) -> Int {
        let wanted = wantedAheadSeconds(playbackRunSeconds: playbackRunSeconds, maxAheadSeconds: maxAheadSeconds)
        let deficit = wanted - bufferedSeconds
        let refilling = bufferedSeconds < Self.lowWater || deficit > Self.refillDeficit
        let allowed = (refilling ? InFlightDefaults.playbackRefilling : InFlightDefaults.playbackSteady)
            + (hasInteractiveRequest ? InFlightDefaults.interactiveExtra : 0)
        guard let cap = callerCap else { return allowed }
        return min(allowed, max(cap, 0))
    }

    /// Requests allowed in flight for buffering jobs and the far part of the ahead buffer
    /// (PLAN 6.5, 6.7 "Buffering jobs"): at most 2, 1 while audio is playing, none when the
    /// caller does not allow downloads (careful mode, not healthy, Wi-Fi only without Wi-Fi).
    /// `callerCap` overrides as for playback requests.
    public static func maxBufferingRequestsInFlight(
        isAudioPlaying: Bool, downloadsAllowed: Bool = true, callerCap: Int? = nil
    ) -> Int {
        guard downloadsAllowed else { return 0 }
        let allowed = isAudioPlaying
            ? RetryDefaults.downloadMaxInFlightWhilePlaying
            : RetryDefaults.downloadMaxInFlight
        guard let cap = callerCap else { return allowed }
        return min(allowed, max(cap, 0))
    }

    // MARK: - Seek and cold start (PLAN 6.2)

    /// Size limit of the first piece after a seek or cold start into a hole: the voice's
    /// first request size (design-2 §2.1, 100 by default). It is a number of characters,
    /// not of seconds: the voice makes the speed, so the same text is the same request at
    /// any speed.
    public var firstPieceCharacters: Int { firstRequestCharacters }

    /// Upper limit of the second piece: 150 characters at 1x, growing with the speed to 300
    /// (about 32 s of listening up to 2x).
    public var secondPieceMaxCharacters: Int {
        let range = SeekBuyingDefaults.secondPieceCharacters
        let scaled = (Double(range.lowerBound) * speed).rounded()
        return min(max(Int(scaled), range.lowerBound), range.upperBound)
    }

    /// Size limit of a piece bought while the ahead target is still growing: worth at most
    /// half the target (4 × the time stayed), so that buying stays in proportion to the stay,
    /// and at least the second-piece size, so that requests do not shrink to single
    /// sentences. Nil once the ramp is over.
    public func rampPieceCharacters(playbackRunSeconds: TimeInterval) -> Int? {
        guard isInStayRamp(playbackRunSeconds: playbackRunSeconds) else { return nil }
        let run = max(playbackRunSeconds, SeekBuyingDefaults.secondPieceAfterSeconds)
        let target = SeekBuyingDefaults.aheadGrowthFactor * run
        return max(secondPieceMaxCharacters, characters(forListeningSeconds: target * SeekBuyingDefaults.rampPieceShare))
    }

    // MARK: - Eviction

    public struct EvictionPlan: Sendable, Hashable {
        /// Behind the playhead and outside the behind setting.
        public var behind: [StoredPiece.ID]
        /// Removed to get under the size cap: audio of superseded voices and speeds first,
        /// then the least recently played.
        public var overCap: [StoredPiece.ID]

        public var all: [StoredPiece.ID] { behind + overCap }
    }

    /// Which stored pieces may be deleted now.
    ///
    /// - `resumePositions`: the resume (listening) position of each recent book, the one
    ///   playing included. A book without an entry is only subject to the size cap.
    /// - Pinned pieces are never evicted.
    /// - Held pieces (`holds`: the downloads, design-3 §7.2) are never evicted either: they
    ///   are exempt from the behind rule and the size cap, and they don't count toward the
    ///   cap. They still count as kept audio for the behind rule of their group, as pinned
    ///   pieces do.
    /// - `currentFingerprints`: the voices and speed playback would use now (design-2 §1.8,
    ///   C3). A group (book, fingerprint) whose fingerprint is not in the set is superseded
    ///   (an old speed, old voice settings, a voice no longer listed): it gets no resume
    ///   reserve and no ahead spare, and it is evicted first under the size cap, least
    ///   recently used first. While a retune is pending, the caller passes the playing
    ///   book's previous fingerprints as current too, since they play across the bridge.
    ///   Nil: every group counts as current (the rule before speed was synthesized).
    /// - Resume reserve: per book and current voice, the pieces from the resume position
    ///   onward are protected until they add up to `resumeReserveSeconds`.
    /// - Behind rule, per book and voice: a piece is behind when it ends at or before the
    ///   resume position. `.audioMinutes(m)` keeps the nearest pieces until they add up to
    ///   m minutes of audio and evicts the rest; `.chapter` evicts those of earlier chapters;
    ///   `.keepAll` evicts none.
    /// - Size cap: if the unpinned, unheld audio left after that exceeds `sizeCapBytes`,
    ///   unreserved pieces go until it fits: first superseded ones, least recently used
    ///   first; then those that are not ahead of a resume position, least-recently-played
    ///   first (never-played pieces count from their creation); then audio ahead of a
    ///   resume position, farthest from it first, so what is played next is the last to go.
    /// - `playingBookID`: the book being listened to. The audio of a current voice it still
    ///   wants ahead (`aheadTargetSeconds` of stored audio, which is already at the speed)
    ///   is spared by the cap even when the cap is smaller than that; evicting it would only
    ///   make the planner buy it again.
    public func evictionPlan(
        pieces: [StoredPiece],
        resumePositions: [String: TextPosition],
        playingBookID: String? = nil,
        currentFingerprints: Set<VoiceFingerprint>? = nil,
        holds: [DownloadHold] = []
    ) -> EvictionPlan {
        let held = DownloadHold.heldIDs(of: pieces, by: holds)
        let groups = Self.groups(of: pieces)
        let ahead = aheadOfResume(
            groups: groups, resumePositions: resumePositions, playingBookID: playingBookID,
            currentFingerprints: currentFingerprints)

        var behind: [StoredPiece.ID] = []
        for group in groups {
            guard let resume = resumePositions[group[0].bookID] else { continue }
            let behindPieces = group.filter { Self.end($0) <= resume }
                .sorted { (Self.end($0), Self.start($0)) > (Self.end($1), Self.start($1)) }
            let isKept = { (piece: StoredPiece) in piece.isPinned || held.contains(piece.id) }
            switch settings.behind {
            case .keepAll:
                break
            case .chapter:
                behind += behindPieces.filter { $0.chapterIndex < resume.chapterIndex && !isKept($0) }.map(\.id)
            case .audioMinutes(let minutes):
                let budget = Double(max(minutes, 0)) * 60
                var kept: TimeInterval = 0
                for piece in behindPieces {
                    if kept >= budget, !isKept(piece) { behind.append(piece.id) }
                    kept += piece.duration
                }
            }
        }

        let behindSet = Set(behind)
        let counted = pieces.filter { !$0.isPinned && !held.contains($0.id) && !behindSet.contains($0.id) }
        var bytes = counted.reduce(Int64(0)) { $0 + Int64($1.byteCount) }
        let superseded = { (piece: StoredPiece) in
            currentFingerprints.map { !$0.contains(piece.fingerprint) } ?? false
        }
        var overCap: [StoredPiece.ID] = []
        let candidates = counted
            .filter { !ahead.reserved.contains($0.id) }
            .sorted { first, second in
                // Superseded voices and speeds go first, least recently used first.
                switch (superseded(first), superseded(second)) {
                case (true, false): return true
                case (false, true): return false
                case (true, true):
                    return (first.lastUsed, first.id.uuidString) < (second.lastUsed, second.id.uuidString)
                case (false, false): break
                }
                // Audio still to be heard goes last, and from its far end.
                switch (ahead.secondsAhead[first.id], ahead.secondsAhead[second.id]) {
                case (nil, .some): return true
                case (.some, nil): return false
                case let (a?, b?) where a != b: return a > b
                case (.some, .some): return first.id.uuidString < second.id.uuidString
                case (nil, nil): return (first.lastUsed, first.id.uuidString) < (second.lastUsed, second.id.uuidString)
                }
            }
        for piece in candidates {
            guard bytes > settings.sizeCapBytes else { break }
            overCap.append(piece.id)
            bytes -= Int64(piece.byteCount)
        }
        return EvictionPlan(behind: behind, overCap: overCap)
    }

    /// The pieces retention would spare whatever the cap: each book's resume reserve and
    /// the playing book's wanted ahead window, for current voices only (as `evictionPlan`
    /// decides them). What a deletion of a download or of kept or other audio leaves in
    /// place as ordinary audio (`DownloadRelease`, `StorageRelease`).
    public func reservedPieces(
        _ pieces: [StoredPiece],
        resumePositions: [String: TextPosition],
        playingBookID: String? = nil,
        currentFingerprints: Set<VoiceFingerprint>? = nil
    ) -> Set<StoredPiece.ID> {
        aheadOfResume(
            groups: Self.groups(of: pieces), resumePositions: resumePositions, playingBookID: playingBookID,
            currentFingerprints: currentFingerprints
        ).reserved
    }

    /// Per group of a current voice with a resume position: the pieces it reserves, and
    /// the audio seconds between the resume position and each piece ahead of it.
    private func aheadOfResume(
        groups: [[StoredPiece]],
        resumePositions: [String: TextPosition],
        playingBookID: String?,
        currentFingerprints: Set<VoiceFingerprint>?
    ) -> (reserved: Set<StoredPiece.ID>, secondsAhead: [StoredPiece.ID: TimeInterval]) {
        var reserved: Set<StoredPiece.ID> = []
        var secondsAhead: [StoredPiece.ID: TimeInterval] = [:]
        // Stored audio is at the listening speed (design-2 §1.7): no `* speed`.
        let wantedAudioSeconds = aheadTargetSeconds
        for group in groups {
            guard let resume = resumePositions[group[0].bookID] else { continue }
            if let currentFingerprints, !currentFingerprints.contains(group[0].fingerprint) { continue }
            let isPlaying = group[0].bookID == playingBookID
            var seconds: TimeInterval = 0
            let ahead = group.filter { Self.end($0) > resume }
                .sorted { (Self.start($0), Self.end($0)) < (Self.start($1), Self.end($1)) }
            for piece in ahead {
                if seconds < settings.resumeReserveSeconds || (isPlaying && seconds < wantedAudioSeconds) {
                    reserved.insert(piece.id)
                }
                secondsAhead[piece.id] = seconds
                seconds += piece.duration
            }
        }
        return (reserved, secondsAhead)
    }

    /// Groups (book, fingerprint) in input order, so results do not depend on hashing.
    private static func groups(of pieces: [StoredPiece]) -> [[StoredPiece]] {
        struct Group: Hashable {
            var bookID: String
            var fingerprint: VoiceFingerprint
        }
        var groupIndex: [Group: Int] = [:]
        var groups: [[StoredPiece]] = []
        for piece in pieces {
            let key = Group(bookID: piece.bookID, fingerprint: piece.fingerprint)
            if let index = groupIndex[key] {
                groups[index].append(piece)
            } else {
                groupIndex[key] = groups.count
                groups.append([piece])
            }
        }
        return groups
    }

    private static func start(_ piece: StoredPiece) -> TextPosition {
        TextPosition(chapterIndex: piece.chapterIndex, utf16Offset: piece.utf16Range.lowerBound)
    }

    private static func end(_ piece: StoredPiece) -> TextPosition {
        TextPosition(chapterIndex: piece.chapterIndex, utf16Offset: piece.utf16Range.upperBound)
    }
}
