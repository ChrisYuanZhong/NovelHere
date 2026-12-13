import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// design-3 §3.5: the Download sheet's figures and warnings. Replaces build 1's
/// `BufferEstimate` tests (the type is replaced).
@Suite struct DownloadEstimateTests {
    private let cjk = DownloadPace(secondsPerCharacter: 0.200, source: .cjkSeed, speed: 1)

    private func inputs(
        hours: Double?, pace: DownloadPace? = nil, ratio: Double = 2, markup: Int = 0, size: Int = 1_000,
        allowance: Int? = 500_000, used: Int = 0, bytesPerSecond: Int = 6_000, free: Int64? = nil,
        playing: Bool = false, already: TimeInterval = 0, holes: Int? = nil
    ) -> DownloadEstimate.Inputs {
        let pace = pace ?? cjk
        let rest = pace.characters(forListeningSeconds: 40 * 3600)
        let wanted = hours.map { min(pace.characters(forListeningSeconds: $0 * 3600), rest) } ?? rest
        return DownloadEstimate.Inputs(
            requestedSeconds: hours.map { $0 * 3600 }, restOfBookCharacters: rest, holeCharacters: holes ?? Int(wanted),
            alreadyDownloadedSeconds: already, pace: pace, countedRatio: ratio, markupPerRequest: markup,
            requestSize: size, monthlyAllowance: allowance, usedThisMonth: used, bytesPerSecond: bytesPerSecond,
            freeBytes: free, isAudioPlaying: playing)
    }

    private func within(_ value: Double, _ expected: Double, _ share: Double = 0.05) -> Bool {
        abs(value - expected) <= abs(expected) * share
    }

    /// The worked numbers of design-3 §3.5 (Chinese, pace 0.200, counted ratio 2), within 5%.
    @Test func theWorkedNumbersOfTheDesign() {
        let rows: [(hours: Double, speed: Double, characters: Int, counted: Double, share: Double, megabytes: Double,
                    minutes: [Double])] = [
            (15, 1, 270_000, 540_000, 1.08, 324, [24, 32, 75]),
            (15, 1.25, 337_500, 675_000, 1.35, 324, [30, 40, 94]),
            (20, 1, 360_000, 720_000, 1.44, 432, [32, 43, 100]),
        ]
        for row in rows {
            let pace = DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: row.speed)
            let markup = DownloadEstimate.rateMarkup(speed: row.speed)
            let estimate = DownloadEstimate(inputs(hours: row.hours, pace: pace, markup: markup))
            #expect(estimate.characters == row.characters)
            #expect(within(Double(estimate.countedCharacters), row.counted))
            #expect(within(estimate.allowanceShare ?? 0, row.share))
            #expect(within(Double(estimate.downloadBytes) / 1_000_000, row.megabytes))
            #expect(estimate.listeningSeconds == row.hours * 3600)
            for (size, minutes) in zip([1_000, 700, 300], row.minutes) {
                let timed = DownloadEstimate(inputs(hours: row.hours, pace: pace, markup: markup, size: size))
                #expect(within((timed.downloadSeconds ?? 0) / 60, minutes))
            }
        }
        // One hour: 18,000 characters, 7%, 22 MB.
        let hour = DownloadEstimate(inputs(hours: 1))
        #expect(hour.characters == 18_000)
        #expect(hour.countedCharacters == 36_000)
        #expect(abs((hour.allowanceShare ?? 0) - 0.072) < 1e-9)
        #expect(within(Double(hour.downloadBytes) / 1_000_000, 22))
    }

    @Test func countedIsHanTwiceAndMarkupPerRequest() {
        // 2,500 holes at 1,000 per request: 3 requests.
        let plain = DownloadEstimate(inputs(hours: nil, ratio: 1.97, holes: 2_500))
        #expect(plain.requests == 3)
        #expect(plain.countedCharacters == 4_925)
        // Prosody at 1.25x: 31 more per request; none at 1x.
        #expect(DownloadEstimate.rateMarkup(speed: 1.25) == 31)
        #expect(DownloadEstimate.rateMarkup(speed: 1) == 0)
        let fast = DownloadEstimate(inputs(hours: nil, ratio: 1.97, markup: 31, holes: 2_500))
        #expect(fast.countedCharacters == 4_925 + 3 * 31)
        // A style adds its wrapper too (measured by the caller).
        let styled = DownloadEstimate(inputs(hours: nil, ratio: 1.97, markup: 31 + 54, holes: 2_500))
        #expect(styled.countedCharacters == 4_925 + 3 * 85)
        // Nothing to buy: nothing counted, no time.
        let none = DownloadEstimate(inputs(hours: nil, holes: 0))
        #expect(none.requests == 0 && none.countedCharacters == 0 && none.downloadSeconds == 0 && none.downloadBytes == 0)
    }

    @Test func shareAndWhatIsLeftThisMonth() {
        let over = DownloadEstimate(inputs(hours: 15, used: 80_000))
        #expect(over.usedThisMonth == 80_000)
        #expect(over.leftThisMonth == 420_000)
        #expect((over.allowanceShare ?? 0) > 1)
        let spent = DownloadEstimate(inputs(hours: 1, used: 600_000))
        #expect(spent.leftThisMonth == 0)
        // A key with no monthly allowance (S0): no share, nothing left to compare.
        let billed = DownloadEstimate(inputs(hours: 15, allowance: nil))
        #expect(billed.allowanceShare == nil)
        #expect(billed.leftThisMonth == nil)
        #expect(!billed.warnings.contains { if case .largeShare = $0 { true } else { false } })
        #expect(!billed.warnings.contains { if case .moreThanLeftThisMonth = $0 { true } else { false } })
        #expect(!billed.warnings.contains(.moreThanLeftThisMonthNotEnforced))
    }

    @Test func sizeFollowsTheFormatAndThePaddingPerRequest() {
        let low = DownloadEstimate(inputs(hours: 1, bytesPerSecond: 6_000))
        let high = DownloadEstimate(inputs(hours: 1, bytesPerSecond: 12_000))
        #expect(high.downloadBytes == 2 * low.downloadBytes)
        // 3,600 s of audio plus 18 requests × 0.84 s.
        #expect(low.downloadBytes == Int64(((3_600 + 18 * 0.84) * 6_000).rounded()))
        // At 1.25x the padding is shorter in listening time; the bytes of the speech are the same.
        let fast = DownloadEstimate(inputs(hours: 1, pace: DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: 1.25)))
        #expect(fast.characters == 22_500)
        #expect(fast.downloadBytes == Int64(((3_600 + 23 * 0.84 / 1.25) * 6_000).rounded()))
    }

    @Test func timeToDownloadUsesOneInFlightWhilePlaying() {
        #expect(abs(DownloadEstimate.startsPerMinute(requestSize: 1_000, isAudioPlaying: false) - 120 / 10.5) < 1e-9)
        #expect(DownloadEstimate.startsPerMinute(requestSize: 300, isAudioPlaying: false) == 12)
        #expect(abs(DownloadEstimate.startsPerMinute(requestSize: 1_000, isAudioPlaying: true) - 60 / 10.5) < 1e-9)
        // A key with a lower limit of its own: its limiter's share for downloads.
        #expect(DownloadEstimate.startsPerMinute(requestSize: 300, isAudioPlaying: false, maxStartsPerMinute: 8) == 8)
        // One request at once (an OpenAI-compatible voice's default) halves the pace.
        #expect(abs(DownloadEstimate.startsPerMinute(
            requestSize: 1_000, isAudioPlaying: false, maxRequestsAtOnce: 1) - 60 / 10.5) < 1e-9)
        // Requests per Minute 3 leaves the download 1 start a minute.
        #expect(DownloadEstimate.startsPerMinute(requestSize: 300, isAudioPlaying: false, maxStartsPerMinute: 1) == 1)
        let idle = DownloadEstimate(inputs(hours: 15))
        let playing = DownloadEstimate(inputs(hours: 15, playing: true))
        #expect(abs((playing.downloadSeconds ?? 0) - 2 * (idle.downloadSeconds ?? 0)) < 1)
    }

    /// Owner question 20: a voice of another service than Azure is timed by what its own
    /// server took per character, and has no time until that is measured. A slow server
    /// (2 s a character, one request at once) takes days, not Azure's minutes.
    @Test func anotherServicesVoiceIsTimedByItsOwnServer() {
        var slow = inputs(hours: 15, size: 1_000)
        slow.maxRequestsAtOnce = 1
        slow.synthesisTime = .measured(secondsPerCharacter: 2)
        let measured = DownloadEstimate(slow)
        // 270 requests of 1,000 characters, 2,000 s each, one at a time.
        #expect(within(measured.downloadSeconds ?? 0, 270 * 2_000))
        #expect(DownloadEstimate.startsPerMinute(
            requestSize: 1_000, isAudioPlaying: false, maxRequestsAtOnce: 1,
            synthesisTime: .measured(secondsPerCharacter: 2)) == 60 / 2_000.0)
        // A fast one is still held to the limiter's share.
        #expect(DownloadEstimate.startsPerMinute(
            requestSize: 300, isAudioPlaying: false, synthesisTime: .measured(secondsPerCharacter: 0.001)) == 12)

        var unknown = inputs(hours: 15, size: 300)
        unknown.synthesisTime = .unmeasured
        let unmeasured = DownloadEstimate(unknown)
        #expect(unmeasured.downloadSeconds == nil)
        // No time, so no slow-download warning; the other figures stay.
        #expect(!unmeasured.warnings.contains(.slowRequestSize))
        #expect(unmeasured.characters == DownloadEstimate(inputs(hours: 15, size: 300)).characters)
        // Nothing to buy takes no time, measured or not.
        var nothing = inputs(hours: nil, holes: 0)
        nothing.synthesisTime = .unmeasured
        #expect(DownloadEstimate(nothing).downloadSeconds == 0)
    }

    @Test func warningThresholds() {
        func has(_ estimate: DownloadEstimate, _ match: (DownloadEstimate.Warning) -> Bool) -> Bool {
            estimate.warnings.contains(where: match)
        }
        // 50%: 125,000 characters is 250,000 counted.
        let half = DownloadEstimate(inputs(hours: nil, holes: 125_000))
        #expect(has(half) { $0 == .largeShare(0.5) })
        let under = DownloadEstimate(inputs(hours: nil, holes: 124_000))
        #expect(!has(under) { if case .largeShare = $0 { true } else { false } })
        // More than this month has left.
        let left = DownloadEstimate(inputs(hours: 1, used: 480_000))
        #expect(has(left) { $0 == .moreThanLeftThisMonth(canFailOver: false) })
        var withFailover = inputs(hours: 1, used: 480_000)
        withFailover.canFailOver = true
        #expect(has(DownloadEstimate(withFailover)) { $0 == .moreThanLeftThisMonth(canFailOver: true) })
        #expect(!has(DownloadEstimate(inputs(hours: 1, used: 400_000))) { if case .moreThanLeftThisMonth = $0 { true } else { false } })
        // An allowance the service doesn't enforce (an OpenAI-compatible voice's): the sheet
        // says nothing stops at it, failover or not, and never that the download moves on
        // or waits when it runs out.
        for canFailOver in [false, true] {
            var counted = inputs(hours: 1, used: 480_000)
            counted.serviceEnforcesAllowance = false
            counted.canFailOver = canFailOver
            let estimate = DownloadEstimate(counted)
            #expect(has(estimate) { $0 == .moreThanLeftThisMonthNotEnforced })
            #expect(!has(estimate) { if case .moreThanLeftThisMonth = $0 { true } else { false } })
        }
        var countedWithRoom = inputs(hours: 1, used: 400_000)
        countedWithRoom.serviceEnforcesAllowance = false
        #expect(!has(DownloadEstimate(countedWithRoom)) { $0 == .moreThanLeftThisMonthNotEnforced })
        // Its share still warns.
        var countedHalf = inputs(hours: nil, holes: 125_000)
        countedHalf.serviceEnforcesAllowance = false
        #expect(has(DownloadEstimate(countedHalf)) { $0 == .largeShare(0.5) })
        // Free space less 500 MB.
        let size = DownloadEstimate(inputs(hours: 1)).downloadBytes
        #expect(has(DownloadEstimate(inputs(hours: 1, free: size + 400_000_000))) { $0 == .lowSpace })
        #expect(!has(DownloadEstimate(inputs(hours: 1, free: size + 600_000_000))) { $0 == .lowSpace })
        #expect(!has(DownloadEstimate(inputs(hours: 1))) { $0 == .lowSpace })
        // Over 45 minutes with a request size under 700.
        #expect(has(DownloadEstimate(inputs(hours: 15, size: 300))) { $0 == .slowRequestSize })
        #expect(!has(DownloadEstimate(inputs(hours: 15, size: 700))) { $0 == .slowRequestSize })
        #expect(!has(DownloadEstimate(inputs(hours: 1, size: 300))) { $0 == .slowRequestSize })
        // Another unfinished download; the starting-voice warning.
        var others = inputs(hours: 1)
        others.hasUnfinishedDownload = true
        others.startingVoiceMayBeOut = "Xiaoxiao"
        let warned = DownloadEstimate(others)
        #expect(warned.warnings.contains(.queued))
        #expect(warned.warnings.contains(.startingVoiceMayBeOut(voice: "Xiaoxiao")))
    }

    @Test func alreadyDownloadedIsNotBoughtAgain() {
        // 15 hours asked, 2 h 10 min stored: only the holes are counted.
        let stored = 7_800.0
        let holes = Int(cjk.characters(forListeningSeconds: 15 * 3600 - stored))
        let estimate = DownloadEstimate(inputs(hours: 15, already: stored, holes: holes))
        #expect(estimate.alreadyDownloadedSeconds == stored)
        #expect(estimate.listeningSeconds == 15 * 3600)
        #expect(estimate.characters == 231_000)
        #expect(estimate.countedCharacters == 462_000)
    }

    @Test func aFixedSpeedVoiceIsEstimatedAtOneX() {
        let speed = DownloadPace.speed(setting: 1.5, isFixedSpeed: true, range: 0.5...2)
        #expect(speed == 1)
        let pace = DownloadPace(secondsPerCharacter: 0.2, source: .cjkSeed, speed: speed)
        let estimate = DownloadEstimate(inputs(hours: 1, pace: pace, markup: DownloadEstimate.rateMarkup(speed: speed)))
        // Listening time is audio time, and no prosody markup is sent.
        #expect(estimate.characters == 18_000)
        #expect(estimate.countedCharacters == 36_000)
    }

    @Test func aLatinSeedIsMarkedEstimated() {
        let latin = DownloadPace.choose(measuredSecondsPerCharacter: 0.21, measuredCharacters: 5_000, script: .other, speed: 1)
        #expect(latin.source == .otherSeed)
        #expect(DownloadEstimate(inputs(hours: 1, pace: latin)).isPaceEstimated)
        #expect(!DownloadEstimate(inputs(hours: 1)).isPaceEstimated)
        let korean = DownloadPace.choose(measuredSecondsPerCharacter: 0.21, measuredCharacters: 5_000, script: .korean, speed: 1)
        #expect(DownloadEstimate(inputs(hours: 1, pace: korean)).isPaceEstimated)
    }

    /// Build 1's `BufferEstimate` figures, carried over: the PLAN 6.1 table holds for the new
    /// estimate at the table's pace, the plan's first assumption of 0.214 (about 21.6 MB per
    /// hour of Chinese, and 250,000 汉字 is the whole month at about 14.9 h).
    @Test func thePlanTableOfBuildOne() {
        let pace = DownloadPace(secondsPerCharacter: 0.214, source: .measured, speed: 1)
        let hour = DownloadEstimate(inputs(hours: nil, pace: pace, holes: 16_822))
        #expect(abs(hour.listeningSeconds - 40 * 3600) < 1)
        #expect(within(Double(hour.downloadBytes) / 1_000_000, 21.7, 0.02))
        let month = DownloadEstimate(inputs(hours: nil, pace: pace, holes: 250_000))
        #expect(month.countedCharacters == 500_000)
        #expect(month.allowanceShare == 1)
        #expect(abs(pace.listeningSeconds(forCharacters: 250_000) / 3600 - 14.86) < 0.01)
    }
}
