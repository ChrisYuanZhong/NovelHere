import Foundation
import ListeningCoordinator
import Testing
@testable import HereBook

/// The Siri sleep timer's length (requests-4 decision 23): 5 to 60 minutes in steps of 5,
/// 15 by default, kept in the app's UserDefaults.
struct SiriSleepTimerLengthTests {
    /// A defaults domain of the test's own, removed afterward.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "SiriSleepTimerLengthTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func theDefaultIsFifteenMinutes() {
        withDefaults { defaults in
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 15)
        }
    }

    @Test(arguments: [
        (0.0, 5), (-20, 5), (4, 5), (7.4, 5), (7.5, 10), (12, 10), (13, 15), (15, 15), (58, 60), (60, 60),
        (61, 60), (500, 60), (1e300, 60),
    ])
    func valuesAreClampedAndRoundedToTheGrid(minutes: Double, expected: Int) {
        #expect(SiriSleepTimerLength.normalized(minutes) == expected)
    }

    @Test func notANumberIsTheDefault() {
        #expect(SiriSleepTimerLength.normalized(.nan) == 15)
        #expect(SiriSleepTimerLength.normalized(.infinity) == 15)
    }

    @Test func aLengthIsKeptOnTheGrid() {
        withDefaults { defaults in
            let length = SiriSleepTimerLength(defaults: defaults)
            length.minutes = 25
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 25)
            #expect(defaults.integer(forKey: SiriSleepTimerLength.key) == 25)
            length.minutes = 27
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 25)
            length.minutes = 90
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 60)
        }
    }

    /// A value written by other code (the settings page's `@AppStorage`, or by hand) is read
    /// back on the grid.
    @Test func anOffGridStoredValueIsReadOnTheGrid() {
        withDefaults { defaults in
            defaults.set(33, forKey: SiriSleepTimerLength.key)
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 35)
            defaults.set(2, forKey: SiriSleepTimerLength.key)
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 5)
            defaults.set("not a number", forKey: SiriSleepTimerLength.key)
            #expect(SiriSleepTimerLength(defaults: defaults).minutes == 15)
        }
    }

    /// "Audiobook sleep timer" with no option runs the stored length; an option wins.
    @Test func noOptionUsesTheStoredLength() {
        withDefaults { defaults in
            let length = SiriSleepTimerLength(defaults: defaults)
            #expect(SleepTimerOption.setting(for: nil, length: length) == .minutes(15))
            length.minutes = 25
            #expect(SleepTimerOption.setting(for: nil, length: length) == .minutes(25))
            #expect(SleepTimerOption.setting(for: .thirtyMinutes, length: length) == .minutes(30))
            #expect(SleepTimerOption.setting(for: .endOfChapter, length: length) == .endOfChapter)
            #expect(SleepTimerOption.setting(for: .off, length: length) == nil)
        }
    }

    @Test func theReplySaysTheStoredLength() {
        var reply = SleepTimerOption.reply(to: .minutes(25), in: Locale(identifier: "en_US"))
        reply.locale = Locale(identifier: "en_US")
        #expect(String(localized: reply) == "HereBook will stop in 25 minutes.")
    }
}
