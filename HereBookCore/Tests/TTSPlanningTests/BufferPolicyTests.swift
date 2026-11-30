import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

@Suite struct BufferArithmeticTests {
    private func policy(ahead: Int = 10, speed: Double = 1, secondsPerCharacter: Double = 0.214, lowData: Bool = false) -> BufferPolicy {
        BufferPolicy(
            settings: BufferSettings(aheadMinutes: ahead), speed: speed,
            secondsPerCharacter: secondsPerCharacter, isLowDataMode: lowData
        )
    }

    @Test func defaults() {
        let settings = BufferSettings()
        #expect(settings.aheadMinutes == 10)
        #expect(settings.behind == .audioMinutes(15))
        #expect(settings.sizeCapBytes == 500_000_000)
        #expect(BufferSettings.aheadMinuteOptions == [2, 5, 10, 20, 30, 60])
        #expect(BufferSettings.behindMinuteOptions == [0, 5, 15, 30])
        #expect(BufferPolicy().secondsPerCharacter == 0.214)
        #expect(BufferPolicy.lowWater == 60)
        #expect(BufferPolicy.urgent == 30)
    }

    /// PLAN 6.1: 10 minutes at 1x is about 2,800 characters, and scales with speed.
    @Test func aheadTargetInCharacters() {
        #expect(policy().aheadTargetCharacters == 2804)                  // 600 / 0.214
        #expect(policy(speed: 1.5).aheadTargetCharacters == 4206)        // 900 / 0.214
        #expect(policy(speed: 3).aheadTargetCharacters == 8411)          // 1800 / 0.214
        #expect(policy(ahead: 2).aheadTargetCharacters == 561)
        #expect(policy(ahead: 60).aheadTargetCharacters == 16822)
        #expect(policy(ahead: 10, secondsPerCharacter: 0.25).aheadTargetCharacters == 2400)   // calibrated voice
        for speed in [1.0, 1.5, 3.0] {
            #expect(policy(speed: speed).aheadTargetSeconds == 600)      // listening time does not depend on speed
        }
    }

    /// PLAN 6.1 table: audio length of one request.
    @Test func requestDurations() {
        let policy = policy()
        #expect(abs(policy.listeningSeconds(forCharacters: 300) - 64.2) < 1e-9)
        #expect(abs(policy.listeningSeconds(forCharacters: 700) - 149.8) < 1e-9)
        #expect(abs(policy.listeningSeconds(forCharacters: 1000) - 214) < 1e-9)
        #expect(abs(self.policy(speed: 2).listeningSeconds(forCharacters: 1000) - 107) < 1e-9)
        #expect(self.policy(speed: 2).listeningSeconds(forAudioSeconds: 60) == 30)
        #expect(policy.characters(forListeningSeconds: 60) == 280)       // ~280 汉字 per minute
    }

    @Test func nearAndFarParts() {
        let ten = policy()
        #expect(ten.nearTargetSeconds == 300)
        #expect(ten.farTargetSeconds == 300)
        #expect(ten.nearTargetCharacters == 1402)
        #expect(ten.nearTargetCharacters + ten.farTargetCharacters == ten.aheadTargetCharacters)

        let two = policy(ahead: 2)
        #expect(two.nearTargetSeconds == 120)
        #expect(two.farTargetSeconds == 0)
        #expect(two.farTargetCharacters == 0)

        let sixty = policy(ahead: 60, speed: 3)
        #expect(sixty.nearTargetSeconds == 300)
        #expect(sixty.farTargetSeconds == 3300)
        #expect(sixty.nearTargetCharacters == 4206)                      // 5 minutes at 3x
    }

    /// PLAN 6.2 / 6.3 (draft 6): the target grows with the time stayed. Replaces the old rule
    /// "the whole first 5 minutes at once, everything after 60 s".
    @Test func theAheadTargetGrowsWithTheTimeStayed() {
        let policy = policy(ahead: 30)
        // Under 3 s: the first piece only, the first request size (100 × 0.214 s).
        #expect(abs(policy.wantedAheadSeconds(playbackRunSeconds: 0) - 21.4) < 1e-9)
        #expect(abs(policy.wantedAheadSeconds(playbackRunSeconds: 2.9) - 21.4) < 1e-9)
        // Then 4 × the time stayed, never below the first piece (continuous at 3 s) ...
        #expect(abs(policy.wantedAheadSeconds(playbackRunSeconds: 3) - 21.4) < 1e-9)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 20) == 80)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 60) == 240)
        #expect(abs(policy.wantedAheadSeconds(playbackRunSeconds: 74.9) - 299.6) < 1e-9)
        // ... reaching the 5-minute figure at 75 s; from there the whole setting is wanted.
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 75) == 1800)
        #expect(policy.isInStayRamp(playbackRunSeconds: 74.9))
        #expect(!policy.isInStayRamp(playbackRunSeconds: 75))
        #expect(policy.wantedAheadCharacters(playbackRunSeconds: 10) == 187)      // 40 s / 0.214
        #expect(policy.wantedAheadCharacters(playbackRunSeconds: 100) == 8411)
        // The target never shrinks while the listener stays.
        var previous: TimeInterval = 0
        for run in stride(from: 0.0, through: 120, by: 0.5) {
            let wanted = policy.wantedAheadSeconds(playbackRunSeconds: run)
            #expect(wanted >= previous)
            previous = wanted
        }
    }

    @Test func aSmallAheadSettingIsNeverRaised() {
        let two = policy(ahead: 2)
        #expect(abs(two.wantedAheadSeconds(playbackRunSeconds: 0) - 21.4) < 1e-9)
        #expect(two.wantedAheadSeconds(playbackRunSeconds: 20) == 80)
        // 4 × 30 s reaches the 2-minute setting; it is held there.
        #expect(two.wantedAheadSeconds(playbackRunSeconds: 30) == 120)
        #expect(two.wantedAheadSeconds(playbackRunSeconds: 59) == 120)
        #expect(two.wantedAheadSeconds(playbackRunSeconds: 600) == 120)
        // Low Data Mode: 5 minutes is all there is, however long playback has run.
        let lowData = BufferPolicy(settings: BufferSettings(aheadMinutes: 30), isLowDataMode: true)
        #expect(lowData.wantedAheadSeconds(playbackRunSeconds: 20) == 80)
        #expect(lowData.wantedAheadSeconds(playbackRunSeconds: 80) == 300)
        #expect(lowData.wantedAheadSeconds(playbackRunSeconds: 8000) == 300)
    }

    /// PLAN 6.7: a lower config playing while a higher one is only rate-limited buys at most
    /// about 2 minutes ahead.
    @Test func theCallersCapOnSecondsAheadIsNeverExceeded() {
        let policy = policy(ahead: 30)
        let cap = PlanningCaps.lowerConfigWhileHigherIsRateLimited.maxAheadSeconds!
        #expect(cap == 120)
        #expect(abs(policy.wantedAheadSeconds(playbackRunSeconds: 0, maxAheadSeconds: cap) - 21.4) < 1e-9)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 0, maxAheadSeconds: 10) == 10)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 20, maxAheadSeconds: cap) == 80)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 40, maxAheadSeconds: cap) == 120)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 6000, maxAheadSeconds: cap) == 120)
        #expect(policy.wantedAheadCharacters(playbackRunSeconds: 6000, maxAheadSeconds: cap) == 561)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 6000, maxAheadSeconds: -5) == 0)
        for run in stride(from: 0.0, through: 200, by: 1) {
            #expect(policy.wantedAheadSeconds(playbackRunSeconds: run, maxAheadSeconds: cap) <= cap)
        }
    }

    /// design-2 §2.1, §2.3: the first piece is the voice's first request size (100 by
    /// default), whatever the speed and the pace; build 1's "about 12 s of listening" is
    /// gone. The second piece is at most 150–300 characters.
    @Test func firstAndSecondPieceSizes() {
        func seeded(_ speed: Double) -> BufferPolicy { self.policy(speed: speed, secondsPerCharacter: 0.2) }
        for speed in [0.5, 1, 2, 3] {
            #expect(seeded(speed).firstPieceCharacters == FirstRequestSize.defaultCharacters)
            #expect(policy(speed: speed).firstPieceCharacters == 100)
        }
        #expect(BufferPolicy(firstRequestCharacters: 250).firstPieceCharacters == 250)
        #expect(BufferPolicy(firstRequestCharacters: 0).firstPieceCharacters == 1)
        // Its listening time follows the pace: about 10 s at 2x (0.1 s per character).
        let fast = BufferPolicy(settings: BufferSettings(aheadMinutes: 30), secondsPerCharacter: 0.1)
        #expect(abs(fast.wantedAheadSeconds(playbackRunSeconds: 0) - 10) < 1e-9)

        #expect(policy(speed: 0.5).secondPieceMaxCharacters == 150)
        #expect(policy().secondPieceMaxCharacters == 150)
        #expect(policy(speed: 1.5).secondPieceMaxCharacters == 225)
        #expect(policy(speed: 2).secondPieceMaxCharacters == 300)
        #expect(policy(speed: 3).secondPieceMaxCharacters == 300)

        // While the target grows a piece is worth at most half the target, and is never
        // smaller than the second piece.
        let policy = policy()
        #expect(policy.rampPieceCharacters(playbackRunSeconds: 3) == 150)
        #expect(policy.rampPieceCharacters(playbackRunSeconds: 15) == 150)     // 30 s = 140 characters
        #expect(policy.rampPieceCharacters(playbackRunSeconds: 20) == 187)     // 40 s / 0.214
        #expect(policy.rampPieceCharacters(playbackRunSeconds: 74) == 692)
        #expect(policy.rampPieceCharacters(playbackRunSeconds: 75) == nil)     // the ramp is over
        #expect(self.policy(speed: 3).rampPieceCharacters(playbackRunSeconds: 10) == 300)
        #expect(self.policy(speed: 3).rampPieceCharacters(playbackRunSeconds: 30) == 841)
    }

    @Test func lowDataModeLimitsAheadToFiveMinutes() {
        #expect(policy(ahead: 60, lowData: true).aheadTargetSeconds == 300)
        #expect(policy(ahead: 60, lowData: true).farTargetSeconds == 0)
        #expect(policy(ahead: 2, lowData: true).aheadTargetSeconds == 120)
    }

    /// The DEBUG `-HBAheadTargetOverride` of the live runs (design-2 §2.5): seconds of
    /// listening instead of the minutes setting, still limited by Low Data Mode.
    @Test func theAheadTargetOverrideReplacesTheSetting() {
        let policy = BufferPolicy(settings: BufferSettings(aheadMinutes: 10), aheadTargetOverrideSeconds: 30)
        #expect(policy.aheadTargetSeconds == 30)
        #expect(policy.nearTargetSeconds == 30)
        #expect(policy.farTargetSeconds == 0)
        #expect(policy.wantedAheadSeconds(playbackRunSeconds: 600) == 30)
        #expect(BufferPolicy(isLowDataMode: true, aheadTargetOverrideSeconds: 900).aheadTargetSeconds == 300)
        #expect(BufferPolicy(aheadTargetOverrideSeconds: -4).aheadTargetSeconds == 0)
        #expect(BufferPolicy(aheadTargetOverrideSeconds: .nan).aheadTargetSeconds == 0)
        #expect(BufferPolicy().aheadTargetSeconds == 600)
    }

    /// PLAN 6.1: 10 minutes of ahead buffer = 1.1% of the month × playback speed.
    @Test func allowanceShareOfOneFill() {
        #expect(abs(policy().aheadAllowanceShare() - 0.011216) < 1e-9)
        #expect(abs(policy(speed: 2).aheadAllowanceShare() - 0.022428) < 1e-9)
        #expect(abs(policy().aheadAllowanceShare(billablePerCharacter: 1, monthlyAllowance: 1_000_000) - 0.002804) < 1e-9)
        #expect(policy().aheadAllowanceShare(monthlyAllowance: 0) == 0)
    }

    @Test func thresholds() {
        let policy = policy()
        #expect(policy.level(bufferedSeconds: 0) == .urgent)
        #expect(policy.level(bufferedSeconds: 29.9) == .urgent)
        #expect(policy.level(bufferedSeconds: 30) == .low)
        #expect(policy.level(bufferedSeconds: 59.9) == .low)
        #expect(policy.level(bufferedSeconds: 60) == .normal)
    }

    /// PLAN 6.3. The numbers are unchanged; what "wanted" means just after a seek follows the
    /// new growing target, so the two expectations about a run of 5 s were rewritten.
    @Test func requestsInFlight() {
        let policy = policy()      // 10 minutes ahead
        // Steady state.
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 600, playbackRunSeconds: 300) == 1)
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 480, playbackRunSeconds: 300) == 1)   // deficit exactly 2 min
        // Deficit over 2 minutes.
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 479, playbackRunSeconds: 300) == 2)
        // Below low water.
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 59, playbackRunSeconds: 300) == 2)
        // Just after a seek the target is 4 × the time stayed (20 s at 5 s), so stored audio
        // above low water is never "2 minutes short" ...
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 200, playbackRunSeconds: 5) == 1)
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 170, playbackRunSeconds: 5) == 1)
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 60, playbackRunSeconds: 5) == 1)
        // ... until the target has grown: at 70 s it is 280 s.
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 159, playbackRunSeconds: 70) == 2)
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 160, playbackRunSeconds: 70) == 1)
        // An interactive request adds one.
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 600, playbackRunSeconds: 300, hasInteractiveRequest: true) == 2)
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 0, playbackRunSeconds: 0, hasInteractiveRequest: true) == 3)
        // A small target is never "2 minutes short" once above low water.
        #expect(self.policy(ahead: 2).maxPlaybackRequestsInFlight(bufferedSeconds: 60, playbackRunSeconds: 300) == 1)
    }

    /// PLAN 6.7 rule 3: exactly one request in flight outside `healthy`; this overrides the
    /// numbers of 6.3 and the cold-start ramp.
    @Test func theCallersCapOverridesTheInFlightNumbers() {
        let policy = policy()
        for buffered: TimeInterval in [0, 30, 59, 200, 600] {
            for run: TimeInterval in [0, 2, 5, 70, 300] {
                for interactive in [false, true] {
                    let free = policy.maxPlaybackRequestsInFlight(
                        bufferedSeconds: buffered, playbackRunSeconds: run, hasInteractiveRequest: interactive)
                    #expect((1...3).contains(free))
                    #expect(policy.maxPlaybackRequestsInFlight(
                        bufferedSeconds: buffered, playbackRunSeconds: run, hasInteractiveRequest: interactive, callerCap: 1) == 1)
                    #expect(policy.maxPlaybackRequestsInFlight(
                        bufferedSeconds: buffered, playbackRunSeconds: run, hasInteractiveRequest: interactive, callerCap: 2) == min(free, 2))
                    #expect(policy.maxPlaybackRequestsInFlight(
                        bufferedSeconds: buffered, playbackRunSeconds: run, hasInteractiveRequest: interactive, callerCap: 0) == 0)
                    #expect(policy.maxPlaybackRequestsInFlight(
                        bufferedSeconds: buffered, playbackRunSeconds: run, hasInteractiveRequest: interactive, callerCap: 9) == free)
                }
            }
        }
        // With a cap on seconds ahead the deficit is measured against the cap.
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 100, playbackRunSeconds: 300) == 2)
        #expect(policy.maxPlaybackRequestsInFlight(bufferedSeconds: 100, playbackRunSeconds: 300, maxAheadSeconds: 120) == 1)
    }

    /// PLAN 6.5 / 6.7 "Buffering jobs": at most 2 in flight, 1 while audio is playing.
    @Test func bufferingJobsInFlight() {
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: false) == 2)
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: true) == 1)
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: false, downloadsAllowed: false) == 0)
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: true, downloadsAllowed: false) == 0)
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: false, callerCap: 1) == 1)
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: false, callerCap: 0) == 0)
        #expect(BufferPolicy.maxBufferingRequestsInFlight(isAudioPlaying: true, callerCap: 5) == 1)
    }

    @Test func invalidInputsFallBackToDefaults() {
        let policy = BufferPolicy(speed: 0, secondsPerCharacter: -1)
        #expect(policy.speed == 1)
        #expect(policy.secondsPerCharacter == 0.214)
    }
}

@Suite struct EvictionTests {
    /// Piece `number` of a chapter covers characters number×100 ..< (number+1)×100: one minute, 1 MB.
    private func piece(
        _ number: Int, book: String = "A", chapter: Int = 0, voice: VoiceFingerprint = testVoice,
        pinned: Bool = false, created: TimeInterval = 0, played: TimeInterval? = nil
    ) -> StoredPiece {
        StoredPiece(
            bookID: book, chapterIndex: chapter, utf16Range: number * 100..<(number + 1) * 100,
            sentences: [], fingerprint: voice, duration: 60, byteCount: 1_000_000, isPinned: pinned,
            createdAt: testDate.addingTimeInterval(created),
            lastPlayed: played.map { testDate.addingTimeInterval($0) }
        )
    }

    private func policy(_ behind: BufferSettings.Behind, cap: Int64 = 500_000_000, reserve: TimeInterval = 180) -> BufferPolicy {
        BufferPolicy(settings: BufferSettings(behind: behind, sizeCapBytes: cap, resumeReserveSeconds: reserve))
    }

    private func at(_ chapter: Int, _ offset: Int) -> [String: TextPosition] {
        ["A": TextPosition(chapterIndex: chapter, utf16Offset: offset)]
    }

    @Test func behindMinutesKeepsTheNearestAudio() {
        let pieces = (0..<10).map { piece($0) }
        // Playhead after all ten: keep the nearest 5 minutes (pieces 9...5).
        let plan = policy(.audioMinutes(5)).evictionPlan(pieces: pieces, resumePositions: at(0, 1000))
        #expect(plan.behind == [4, 3, 2, 1, 0].map { pieces[$0].id })
        #expect(plan.overCap == [])
        #expect(plan.all == plan.behind)

        // Playhead inside piece 9: it is not behind; pieces 8...4 are kept.
        let inside = policy(.audioMinutes(5)).evictionPlan(pieces: pieces, resumePositions: at(0, 950))
        #expect(inside.behind == [3, 2, 1, 0].map { pieces[$0].id })

        #expect(policy(.audioMinutes(0)).evictionPlan(pieces: pieces, resumePositions: at(0, 1000)).behind.count == 10)
        #expect(policy(.audioMinutes(15)).evictionPlan(pieces: pieces, resumePositions: at(0, 1000)).behind == [])
        #expect(policy(.audioMinutes(30)).evictionPlan(pieces: pieces, resumePositions: at(0, 1000)).behind == [])
    }

    @Test func nothingAheadOfThePlayheadIsBehind() {
        let pieces = (0..<10).map { piece($0) }
        let plan = policy(.audioMinutes(0)).evictionPlan(pieces: pieces, resumePositions: at(0, 300))
        #expect(plan.behind == [2, 1, 0].map { pieces[$0].id })
    }

    @Test func behindCountsAcrossChapters() {
        let pieces = (0..<4).map { piece($0, chapter: 0) } + (0..<4).map { piece($0, chapter: 1) }
        // Playhead at the end of chapter 1: 4 minutes there, so 1 more minute from chapter 0.
        let plan = policy(.audioMinutes(5)).evictionPlan(pieces: pieces, resumePositions: at(1, 400))
        #expect(plan.behind == [2, 1, 0].map { pieces[$0].id })
    }

    @Test func behindChapterKeepsThePlayheadChapter() {
        let earlier = (0..<2).map { piece($0, chapter: 0) }
        let current = (0..<3).map { piece($0, chapter: 1) }
        let plan = policy(.chapter).evictionPlan(pieces: earlier + current, resumePositions: at(1, 200))
        #expect(plan.behind == [earlier[1].id, earlier[0].id])
    }

    @Test func keepAllEvictsNothingBehind() {
        let pieces = (0..<10).map { piece($0) }
        #expect(policy(.keepAll).evictionPlan(pieces: pieces, resumePositions: at(0, 1000)).all == [])
    }

    @Test func pinnedPiecesAreNeverEvicted() {
        var pieces = (0..<10).map { piece($0) }
        pieces[0].isPinned = true
        pieces[3].isPinned = true
        let plan = policy(.audioMinutes(0), cap: 0).evictionPlan(pieces: pieces, resumePositions: at(0, 1000))
        #expect(Set(plan.all) == Set([1, 2, 4, 5, 6, 7, 8, 9].map { pieces[$0].id }))

        // A pinned piece still counts as kept audio: pinned 9...5 use up the 5 minutes.
        var nearPinned = (0..<10).map { piece($0) }
        for index in 5..<10 { nearPinned[index].isPinned = true }
        let behind = policy(.audioMinutes(5)).evictionPlan(pieces: nearPinned, resumePositions: at(0, 1000)).behind
        #expect(behind == [4, 3, 2, 1, 0].map { nearPinned[$0].id })
    }

    @Test func booksWithoutAResumePositionAreOnlyCapped() {
        let pieces = (0..<10).map { piece($0) } + (0..<10).map { piece($0, book: "B") }
        let none = policy(.audioMinutes(0)).evictionPlan(pieces: pieces, resumePositions: [:])
        #expect(none.all == [])
        let onlyA = policy(.audioMinutes(0)).evictionPlan(pieces: pieces, resumePositions: at(0, 1000))
        #expect(Set(onlyA.behind) == Set(pieces.prefix(10).map(\.id)))
    }

    @Test func voicesAreCountedSeparately() {
        let first = (0..<10).map { piece($0) }
        let second = (0..<10).map { piece($0, voice: otherVoice) }
        let plan = policy(.audioMinutes(5)).evictionPlan(pieces: first + second, resumePositions: at(0, 1000))
        #expect(plan.behind == [4, 3, 2, 1, 0].map { first[$0].id } + [4, 3, 2, 1, 0].map { second[$0].id })
    }

    @Test func resumeReserveSurvivesTheSizeCap() {
        // Six minutes ahead of the resume position, three behind; cap of zero bytes.
        let pieces = (0..<9).map { piece($0, created: Double($0)) }
        let plan = policy(.keepAll, cap: 0).evictionPlan(pieces: pieces, resumePositions: at(0, 350))
        // Pieces 3 (contains the position), 4 and 5 are the 3-minute reserve.
        #expect(plan.behind == [])
        // Heard audio goes first; of the unheard audio the farthest goes first.
        #expect(plan.overCap == [0, 1, 2, 8, 7, 6].map { pieces[$0].id })

        // A longer reserve protects more.
        let longer = policy(.keepAll, cap: 0, reserve: 300).evictionPlan(pieces: pieces, resumePositions: at(0, 350))
        #expect(longer.overCap == [0, 1, 2, 8].map { pieces[$0].id })

        // Each recent book has its own reserve.
        let other = (0..<5).map { piece($0, book: "B", created: 100 + Double($0)) }
        let positions = ["A": TextPosition(chapterIndex: 0, utf16Offset: 350), "B": TextPosition(chapterIndex: 0, utf16Offset: 0)]
        let both = policy(.keepAll, cap: 0).evictionPlan(pieces: pieces + other, resumePositions: positions)
        #expect(Set(both.overCap) == Set([0, 1, 2, 6, 7, 8].map { pieces[$0].id } + [other[3].id, other[4].id]))
    }

    @Test func sizeCapEvictsLeastRecentlyPlayedFirst() {
        let pieces = [
            piece(0, created: 0, played: 100),
            piece(1, created: 0, played: 50),
            piece(2, created: 10),              // never played: counts from creation
            piece(3, created: 0, played: 200),
            piece(4, created: 300),
            piece(5, created: 0, played: 75),
        ]
        // 6 MB stored, 3 MB allowed: the three least recently used go, in that order.
        let plan = policy(.keepAll, cap: 3_000_000).evictionPlan(pieces: pieces, resumePositions: [:])
        #expect(plan.overCap == [pieces[2].id, pieces[1].id, pieces[5].id])
        #expect(plan.behind == [])

        #expect(policy(.keepAll, cap: 6_000_000).evictionPlan(pieces: pieces, resumePositions: [:]).all == [])
        #expect(policy(.keepAll, cap: 5_999_999).evictionPlan(pieces: pieces, resumePositions: [:]).overCap == [pieces[2].id])
    }

    @Test func pinnedAudioIsExemptFromTheCap() {
        var pieces = (0..<6).map { piece($0, created: Double($0)) }
        pieces[0].isPinned = true
        pieces[0].byteCount = 900_000_000
        // 5 MB unpinned under a 5 MB cap: nothing to do, however large the pinned audio is.
        #expect(policy(.keepAll, cap: 5_000_000).evictionPlan(pieces: pieces, resumePositions: [:]).all == [])
        let plan = policy(.keepAll, cap: 4_000_000).evictionPlan(pieces: pieces, resumePositions: [:])
        #expect(plan.overCap == [pieces[1].id])
    }

    @Test func behindEvictionsCountBeforeTheCapIsApplied() {
        let pieces = (0..<6).map { piece($0, created: Double($0)) }
        // The behind rule removes pieces 0...2, which already brings 6 MB down to the 3 MB cap.
        let plan = policy(.audioMinutes(0), cap: 3_000_000, reserve: 0).evictionPlan(pieces: pieces, resumePositions: at(0, 300))
        #expect(Set(plan.behind) == Set(pieces.prefix(3).map(\.id)))
        #expect(plan.overCap == [])
    }
}

/// Speed is a synthesis setting (design-2 §1.7, §1.8, C3) and downloads hold audio
/// (design-3 §7.2): retention by current fingerprints, with held pieces exempt.
@Suite struct EvictionBySettingsTests {
    private let fast = VoiceFingerprint(
        serviceFamily: testVoice.serviceFamily, voice: testVoice.voice, style: testVoice.style, pitch: testVoice.pitch,
        outputFormat: testVoice.outputFormat, serverRate: "1.50")

    /// Piece `number` of chapter `chapter` covers characters number×100 ..< (number+1)×100:
    /// one minute, 1 MB.
    private func piece(
        _ number: Int, book: String = "A", chapter: Int = 0, voice: VoiceFingerprint = testVoice,
        pinned: Bool = false, created: TimeInterval = 0, played: TimeInterval? = nil
    ) -> StoredPiece {
        StoredPiece(
            bookID: book, chapterIndex: chapter, utf16Range: number * 100..<(number + 1) * 100,
            sentences: [], fingerprint: voice, duration: 60, byteCount: 1_000_000, isPinned: pinned,
            createdAt: testDate.addingTimeInterval(created), lastPlayed: played.map { testDate.addingTimeInterval($0) })
    }

    private func policy(_ behind: BufferSettings.Behind, ahead: Int = 10, cap: Int64, speed: Double = 1) -> BufferPolicy {
        BufferPolicy(
            settings: BufferSettings(aheadMinutes: ahead, behind: behind, sizeCapBytes: cap, resumeReserveSeconds: 180),
            speed: speed)
    }

    private let resume = ["A": TextPosition(chapterIndex: 0, utf16Offset: 0)]

    @Test func supersededSpeedsGetNoReserveAndGoFirst() {
        // Current audio ahead (10 minutes) and old-speed audio over the same text.
        let current = (0..<10).map { piece($0, created: 100 + Double($0)) }
        let old = (0..<10).map { piece($0, voice: fast, created: Double($0)) }
        let plan = policy(.keepAll, cap: 12_000_000).evictionPlan(
            pieces: current + old, resumePositions: resume, playingBookID: "A", currentFingerprints: [testVoice])
        // 20 MB under 12 MB: the eight old-speed pieces go, least recently used first; the
        // current ones are the playing book's wanted window and stay.
        #expect(plan.overCap == (0..<8).map { old[$0].id })
        #expect(plan.behind == [])

        // Without the set (the old rule) every voice is current and has its own reserve.
        let legacy = policy(.keepAll, cap: 12_000_000).evictionPlan(
            pieces: current + old, resumePositions: resume, playingBookID: "A")
        #expect(!legacy.overCap.contains(old[0].id))
    }

    @Test func supersededGroupsLoseTheResumeReserve() {
        // No book is playing: only the 3-minute resume reserve is protected, for current audio.
        let old = (0..<4).map { piece($0, voice: fast, created: Double($0)) }
        let plan = policy(.keepAll, cap: 0).evictionPlan(
            pieces: old, resumePositions: resume, currentFingerprints: [testVoice])
        #expect(plan.overCap == old.map(\.id))
        let asCurrent = policy(.keepAll, cap: 0).evictionPlan(
            pieces: old, resumePositions: resume, currentFingerprints: [testVoice, fast])
        #expect(asCurrent.overCap == [old[3].id])
    }

    @Test func theWantedWindowIsStoredAudioWhateverTheSpeed() {
        // 10 minutes ahead is 10 minutes of stored audio, at 1x or 2x (it used to be
        // 20 minutes at 2x).
        let pieces = (0..<15).map { piece($0, created: Double($0)) }
        for speed in [1.0, 2.0] {
            let plan = policy(.keepAll, cap: 0, speed: speed).evictionPlan(
                pieces: pieces, resumePositions: resume, playingBookID: "A", currentFingerprints: [testVoice])
            #expect(plan.overCap == [14, 13, 12, 11, 10].map { pieces[$0].id })
        }
        #expect(BufferPolicy(settings: BufferSettings(aheadMinutes: 10), speed: 2).reservedPieces(
            pieces, resumePositions: resume, playingBookID: "A").count == 10)
    }

    @Test func heldPiecesAreExemptAndNotCountedTowardTheCap() {
        let pieces = (0..<10).map { piece($0, created: Double($0)) }
        let hold = DownloadHold(
            bookID: "A", fingerprints: [testVoice], start: TextPosition(chapterIndex: 0, utf16Offset: 0),
            end: TextPosition(chapterIndex: 0, utf16Offset: 500))
        // Playhead after all ten, keep nothing behind, cap 2 MB.
        let behind = ["A": TextPosition(chapterIndex: 0, utf16Offset: 1000)]
        let plan = policy(.audioMinutes(0), cap: 2_000_000).evictionPlan(
            pieces: pieces, resumePositions: behind, holds: [hold])
        // Pieces 0...4 are held: never behind, never over the cap. 5...9 are behind.
        #expect(Set(plan.behind) == Set((5..<10).map { pieces[$0].id }))
        #expect(plan.overCap == [])

        // Held audio doesn't count toward the cap: 5 MB held + 5 MB not, cap 5 MB, no book.
        let capped = policy(.keepAll, cap: 5_000_000).evictionPlan(pieces: pieces, resumePositions: [:], holds: [hold])
        #expect(capped.all == [])
        let tighter = policy(.keepAll, cap: 3_000_000).evictionPlan(pieces: pieces, resumePositions: [:], holds: [hold])
        #expect(tighter.overCap == [5, 6].map { pieces[$0].id })
    }

    @Test func aHoldOfAnotherSpeedDoesNotHold() {
        let pieces = (0..<3).map { piece($0) }
        let hold = DownloadHold(
            bookID: "A", fingerprints: [fast], start: TextPosition(chapterIndex: 0, utf16Offset: 0),
            end: TextPosition(chapterIndex: 9, utf16Offset: 0))
        let plan = policy(.keepAll, cap: 0).evictionPlan(pieces: pieces, resumePositions: [:], holds: [hold])
        #expect(plan.overCap.count == 3)
    }

    @Test func heldPiecesBehindAreKeptAndCountAsKeptAudio() {
        let pieces = (0..<10).map { piece($0) }
        let resume = ["A": TextPosition(chapterIndex: 0, utf16Offset: 1000)]
        // Far behind and held (0, 1): kept beyond the 5 minutes.
        let far = DownloadHold(
            bookID: "A", fingerprints: [testVoice], start: TextPosition(chapterIndex: 0, utf16Offset: 0),
            end: TextPosition(chapterIndex: 0, utf16Offset: 200))
        #expect(policy(.audioMinutes(5), cap: 500_000_000).evictionPlan(
            pieces: pieces, resumePositions: resume, holds: [far]).behind == [4, 3, 2].map { pieces[$0].id })
        // Near and held (6...9): they use up 4 of the 5 minutes, as pinned audio does.
        let near = DownloadHold(
            bookID: "A", fingerprints: [testVoice], start: TextPosition(chapterIndex: 0, utf16Offset: 600),
            end: TextPosition(chapterIndex: 0, utf16Offset: 1000))
        #expect(policy(.audioMinutes(5), cap: 500_000_000).evictionPlan(
            pieces: pieces, resumePositions: resume, holds: [near]).behind == [4, 3, 2, 1, 0].map { pieces[$0].id })
    }
}

