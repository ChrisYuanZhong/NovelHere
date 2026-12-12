import Foundation
import ListeningCoordinator
import Testing
@testable import NovelHere

/// The app's one sleep timer length (requests-4 decision 23): 5 to 60 minutes in steps of 5,
/// 15 by default, kept in the app's UserDefaults.
struct SleepTimerLengthTests {
    /// A defaults domain of the test's own, removed afterward.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "SleepTimerLengthTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test func theDefaultIsFifteenMinutes() {
        withDefaults { defaults in
            #expect(SleepTimerLength(defaults: defaults).minutes == 15)
        }
    }

    @Test(arguments: [
        (0.0, 5), (-20, 5), (4, 5), (7.4, 5), (7.5, 10), (12, 10), (13, 15), (15, 15), (58, 60), (60, 60),
        (61, 60), (500, 60), (1e300, 60),
    ])
    func valuesAreClampedAndRoundedToTheGrid(minutes: Double, expected: Int) {
        #expect(SleepTimerLength.normalized(minutes) == expected)
    }

    @Test func notANumberIsTheDefault() {
        #expect(SleepTimerLength.normalized(.nan) == 15)
        #expect(SleepTimerLength.normalized(.infinity) == 15)
    }

    @Test func aLengthIsKeptOnTheGrid() {
        withDefaults { defaults in
            let length = SleepTimerLength(defaults: defaults)
            length.minutes = 25
            #expect(SleepTimerLength(defaults: defaults).minutes == 25)
            #expect(defaults.integer(forKey: SleepTimerLength.key) == 25)
            length.minutes = 27
            #expect(SleepTimerLength(defaults: defaults).minutes == 25)
            length.minutes = 90
            #expect(SleepTimerLength(defaults: defaults).minutes == 60)
        }
    }

    /// A value written by other code (the settings page's `@AppStorage`, or by hand) is read
    /// back on the grid.
    @Test func anOffGridStoredValueIsReadOnTheGrid() {
        withDefaults { defaults in
            defaults.set(33, forKey: SleepTimerLength.key)
            #expect(SleepTimerLength(defaults: defaults).minutes == 35)
            defaults.set(2, forKey: SleepTimerLength.key)
            #expect(SleepTimerLength(defaults: defaults).minutes == 5)
            defaults.set("not a number", forKey: SleepTimerLength.key)
            #expect(SleepTimerLength(defaults: defaults).minutes == 15)
        }
    }

    /// Every minutes timer set (the player, Siri with a length) becomes the one length the
    /// player and the Siri Shortcuts page show; the chapter settings and Off keep it.
    @Test func aMinutesTimerBecomesTheLength() {
        withDefaults { defaults in
            let length = SleepTimerLength(defaults: defaults)
            length.adopt(.minutes(30))
            #expect(SleepTimerLength(defaults: defaults).minutes == 30)
            length.adopt(.endOfChapter)
            length.adopt(.chapters(3))
            length.adopt(nil)
            #expect(SleepTimerLength(defaults: defaults).minutes == 30)
            length.adopt(.minutes(7))
            #expect(SleepTimerLength(defaults: defaults).minutes == 5)
        }
    }

    /// "Audiobook sleep timer" with no option runs the stored length; an option wins.
    @Test func noOptionUsesTheStoredLength() {
        withDefaults { defaults in
            let length = SleepTimerLength(defaults: defaults)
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
        #expect(String(localized: reply) == "NovelHere will stop in 25 minutes.")
    }
}
