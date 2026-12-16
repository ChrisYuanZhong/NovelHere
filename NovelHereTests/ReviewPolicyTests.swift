import Foundation
import Testing
@testable import NovelHere

struct ReviewPolicyTests {
    @Test func launchMilestones() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var policy = ReviewPolicy()
        policy.minimumDaysBetweenAttempts = 0
        var attempts = [Int]()
        for launch in 1...40 {
            policy.recordLaunch(in: defaults)
            #expect(!policy.qualifies(seconds: 299, in: defaults))
            if policy.qualifies(seconds: 300, in: defaults) && policy.takeAttempt(in: defaults) {
                attempts.append(launch)
            }
            #expect(!policy.takeAttempt(in: defaults))
        }
        #expect(attempts == [3, 10, 20])
    }

    @Test func fastLaunchesWaitForTheMinimumInterval() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = ReviewPolicy()
        let now = Date()
        for _ in 1...3 { policy.recordLaunch(in: defaults) }
        #expect(policy.takeAttempt(in: defaults, now: now))
        for _ in 4...10 { policy.recordLaunch(in: defaults) }
        #expect(!policy.takeAttempt(in: defaults, now: now.addingTimeInterval(7 * 86400 - 1)))
        #expect(policy.takeAttempt(in: defaults, now: now.addingTimeInterval(7 * 86400)))
    }

    @Test func missedMilestonesDoNotStack() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var policy = ReviewPolicy()
        policy.minimumDaysBetweenAttempts = 0
        policy.launchMilestones = [2, 4, 8]
        for _ in 1...5 { policy.recordLaunch(in: defaults) }
        policy.enabled = false
        #expect(!policy.takeAttempt(in: defaults))
        policy.enabled = true
        #expect(policy.qualifies(seconds: 300, in: defaults))
        #expect(policy.takeAttempt(in: defaults))
        policy.recordLaunch(in: defaults)
        #expect(!policy.takeAttempt(in: defaults))
    }

    @Test func recurringRequestsFollowTheFirstAttempt() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = ReviewPolicy()
        let start = Date()
        func day(_ n: Int) -> Date { start.addingTimeInterval(Double(n) * 86400) }
        for launch in 1...20 {
            policy.recordLaunch(in: defaults)
            if [3, 10, 20].contains(launch) {
                #expect(policy.takeAttempt(in: defaults, now: day(launch - 3)))
            }
        }
        #expect(!policy.takeAttempt(in: defaults, now: day(365).addingTimeInterval(-1)))
        #expect(policy.qualifies(seconds: 300, in: defaults, now: day(365)))
        #expect(policy.takeAttempt(in: defaults, now: day(365)))
        #expect(!policy.takeAttempt(in: defaults, now: day(489)))
        #expect(policy.takeAttempt(in: defaults, now: day(490)))
        #expect(policy.takeAttempt(in: defaults, now: day(700)))
        #expect(!policy.takeAttempt(in: defaults, now: day(824)))
        #expect(policy.takeAttempt(in: defaults, now: day(825)))
    }
}
