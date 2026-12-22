import CoreModel
import Foundation
import SwiftUI
import Testing
@testable import NovelHere

/// The name the Save Theme alert offers (design-2 §4.1): "My Theme", then "My Theme 2",
/// "My Theme 3" …, the smallest number no theme's name takes, compared case-insensitively.
struct ThemeDefaultNameTests {
    private func name(_ taken: [String]) -> String {
        UserTheme.defaultName(taken: taken, first: "My Theme", numbered: { "My Theme \($0)" })
    }

    @Test func theFirstThemeIsMyTheme() {
        #expect(name([]) == "My Theme")
        #expect(name(["Night", "Sepia"]) == "My Theme")
    }

    @Test func thenMyTheme2() {
        #expect(name(["My Theme"]) == "My Theme 2")
        #expect(name(["My Theme", "My Theme 2"]) == "My Theme 3")
    }

    @Test func theSmallestFreeNumber() {
        #expect(name(["My Theme", "My Theme 3"]) == "My Theme 2")
        #expect(name(["My Theme 2"]) == "My Theme")
    }

    @Test func comparedCaseInsensitively() {
        #expect(name(["my theme"]) == "My Theme 2")
        #expect(name(["MY THEME", "my theme 2"]) == "My Theme 3")
        #expect(name(["  My Theme  "]) == "My Theme 2")
    }

    @Test func inChinese() {
        let taken = ["我的主题", "我的主题 2"]
        #expect(UserTheme.defaultName(taken: taken, first: "我的主题", numbered: { "我的主题 \($0)" }) == "我的主题 3")
    }

    /// The app's own strings (the test host runs in English).
    @Test func theAppsLocalizedName() {
        #expect(UserTheme.defaultName(taken: []) == "My Theme")
        #expect(UserTheme.defaultName(taken: ["My Theme"]) == "My Theme 2")
    }

    /// The draft's base is the built-in it was made from; build 1's theme without one goes
    /// back to Paper.
    @Test func aDraftsBase() {
        let dark = ThemeDraft(theme: UserTheme(name: nil, page: .color(ReaderColor(hex: 0x203040)), basedOn: .dark))
        #expect(dark.base == .dark)
        let legacy = ThemeDraft(theme: UserTheme(name: nil, page: .color(ReaderColor(hex: 0x203040))))
        #expect(legacy.base == .paper)
    }
}

/// Settings' default themes (decision 146).
struct DefaultThemePickerTests {
    private let mine = UserTheme(name: "Mine", page: .color(ReaderColor(hex: 0x203040)))

    /// Every picked theme has a row, once, also before the list of the user's themes is read.
    @Test func aPickedThemeIsAlwaysListed() {
        let other = UserTheme(name: "Other", page: .color(ReaderColor(hex: 0xFFF5CC)))
        #expect(AppearanceSettingsSection.userThemes([], picked: ReaderThemes()).isEmpty)
        #expect(AppearanceSettingsSection.userThemes([], picked: ReaderThemes(both: .user(mine))) == [.user(mine)])
        #expect(AppearanceSettingsSection.userThemes([mine, other], picked: ReaderThemes(dark: .user(mine))) == [.user(mine), .user(other)])
    }

    @Test func systemLeavesLightOrDarkToTheDevice() {
        #expect(AppColorScheme.allCases.map(\.colorScheme) == [nil, .light, .dark])
    }
}

/// The user themes' writes (design-2 §4.4): in order, and an in-place edit written at most
/// once per interval, its last value at the flush.
@MainActor
struct ThemeWriteQueueTests {
    private final class Writes {
        var names: [String?] = []
    }

    private func theme(_ name: String) -> UserTheme {
        UserTheme(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: name, page: .color(ReaderColor(hex: 0x112233)))
    }

    @Test func aBurstOfEditsIsWrittenFirstAndLast() async throws {
        let queue = ThemeWriteQueue()
        let writes = Writes()
        let write: (UserTheme) async -> Void = { writes.names.append($0.name) }
        // Ten ticks of a dragged color, 100 ms apart in the app, here at once.
        for index in 1...10 { queue.schedule(theme("edit \(index)"), write: write) }
        await queue.settled()
        #expect(writes.names == ["edit 1"])
        #expect(queue.pending?.name == "edit 10")
        // The rest after the interval: one write of the last value.
        try await Task.sleep(for: ThemeWriteQueue.interval + .milliseconds(150))
        await queue.settled()
        #expect(writes.names == ["edit 1", "edit 10"])
        #expect(queue.pending == nil)
    }

    @Test func flushWritesThePendingEditNow() async {
        let queue = ThemeWriteQueue()
        let writes = Writes()
        let write: (UserTheme) async -> Void = { writes.names.append($0.name) }
        queue.schedule(theme("first"), write: write)
        queue.schedule(theme("second"), write: write)
        queue.flush()
        await queue.settled()
        #expect(writes.names == ["first", "second"])
        queue.flush()
        await queue.settled()
        #expect(writes.names == ["first", "second"])
    }

    @Test func writesRunInTheOrderAskedFor() async {
        let queue = ThemeWriteQueue()
        let writes = Writes()
        queue.enqueue {
            try? await Task.sleep(for: .milliseconds(50))
            writes.names.append("save")
        }
        queue.schedule(theme("edit"), write: { writes.names.append($0.name) })
        queue.enqueue { writes.names.append("delete") }
        await queue.settled()
        #expect(writes.names == ["save", "edit", "delete"])
    }
}
