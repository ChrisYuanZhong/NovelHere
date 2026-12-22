import CoreModel
import Foundation
import Listening
import UIKit

/// A theme being made from a built-in (design-2 §4.4): edited in the appearance sheet,
/// shown on the page, and saved only once it is named. Its picture, if it has one, was
/// taken in for it and is held by the facade until the draft is saved or discarded.
struct ThemeDraft: Equatable {
    var theme: UserTheme

    /// The built-in it was made from, which Discard goes back to.
    var base: BuiltInTheme { theme.basedOn ?? .paper }
}

/// What waits while a draft is being named (design-2 §4.4): closing the sheet (Done), or
/// selecting the theme tapped.
enum ThemePendingAction: Equatable {
    case close
    case select(ReaderTheme)
}

/// The appearance's and the user themes' writes, one after another in the order they were
/// asked for, and the in-place edits of the selected theme coalesced (design-2 §4.4): a
/// color dragged across
/// the picker changes the page every 100 ms but writes the theme at most once per
/// `interval`, and its last value when the sheet closes or the app goes to the background
/// (`flush`).
final class ThemeWriteQueue {
    static let interval = Duration.milliseconds(500)

    /// The in-place edit not written yet.
    private(set) var pending: UserTheme?
    private var write: ((UserTheme) async -> Void)?
    private var timer: Task<Void, Never>?
    private var lastWrite: ContinuousClock.Instant?
    private var chain: Task<Void, Never>?
    private let clock = ContinuousClock()

    /// Runs `work` after every write asked for before it.
    func enqueue(_ work: @escaping () async -> Void) {
        chain = Task { [previous = chain] in
            await previous?.value
            await work()
        }
    }

    /// Keeps `theme` as the next in-place write: written at once when nothing was written
    /// in the last `interval`, else when it has passed. A later edit replaces it.
    func schedule(_ theme: UserTheme, write: @escaping (UserTheme) async -> Void) {
        pending = theme
        self.write = write
        guard timer == nil else { return }
        let wait = lastWrite.map { max(.zero, Self.interval - (clock.now - $0)) } ?? .zero
        guard wait > .zero else { return flush() }
        timer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.timer = nil
            self?.flush()
        }
    }

    /// Writes the pending in-place edit now, after the writes before it.
    func flush() {
        timer?.cancel()
        timer = nil
        guard let theme = pending, let write else { return }
        pending = nil
        lastWrite = clock.now
        enqueue { await write(theme) }
    }

    /// Waits for every write asked for so far.
    func settled() async {
        await chain?.value
    }
}

// The user's themes in the appearance sheet (design-2 §4.4): drafts made from a built-in,
// in-place edits of the selected theme, names, renames and deletes. Built-ins are never
// changed: an edit while one is in effect starts a draft.
extension AppModel {
    /// The theme on the page: the draft while there is one, else the appearance's for light or
    /// dark mode.
    func themeInEffect(systemIsDark: Bool) -> ReaderTheme {
        themeDraft.map { .user($0.theme) } ?? readerAppearance.themes[isDark: systemIsDark]
    }

    /// The user theme the sheet's editors change: the draft, or the user theme on the page.
    func editedTheme(systemIsDark: Bool) -> UserTheme? {
        themeInEffect(systemIsDark: systemIsDark).userTheme
    }

    /// Changes the page or the text color of the theme in effect:
    /// - a draft is changed (a picture it replaces is let go at once);
    /// - the selected user theme is changed in place: shown at once, written at most once per
    ///   `ThemeWriteQueue.interval` (`writesNow` writes it at once: a new picture);
    /// - while a built-in is in effect, a draft based on it starts with the built-in's page and
    ///   the automatic text color.
    func editTheme(systemIsDark: Bool, writesNow: Bool = false, _ change: (inout UserTheme) -> Void) {
        if var draft = themeDraft {
            let picture = draft.theme.picture
            change(&draft.theme)
            themeDraft = draft
            if let picture, picture != draft.theme.picture { release(picture) }
            return
        }
        if var theme = editedTheme(systemIsDark: systemIsDark) {
            change(&theme)
            showSelected(theme)
            themeWrites.schedule(theme) { [weak self] theme in await self?.writeUserTheme(theme) }
            if writesNow { themeWrites.flush() }
            return
        }
        let base = readerAppearance.themes[isDark: systemIsDark].builtIn ?? .paper
        var theme = UserTheme(name: nil, page: .color(base.palette.background), basedOn: base)
        change(&theme)
        themeDraft = ThemeDraft(theme: theme)
    }

    /// Selects a theme for light or dark mode (a swatch tapped with no draft, for the mode the
    /// app is in; Settings' default themes): the in-place edits are written first.
    func selectTheme(_ theme: ReaderTheme, isDark: Bool) {
        themeWrites.flush()
        var appearance = readerAppearance
        appearance.themes[isDark: isDark] = theme
        setReaderAppearance(appearance)
    }

    /// Keeps the draft under a name (trimmed; the default name when empty): saved, selected for
    /// the mode the app is in, and the draft gone.
    func saveThemeDraft(named name: String, systemIsDark: Bool) {
        guard var draft = themeDraft else { return }
        draft.theme.name = UserTheme.normalizedName(name) ?? defaultThemeName()
        let theme = draft.theme
        themeWrites.flush()
        userThemes.append(theme)
        themeDraft = nil
        var appearance = readerAppearance
        appearance.themes[isDark: systemIsDark] = .user(theme)
        setReaderAppearance(appearance)
        let services = services
        themeWrites.enqueue { await services.saveUserTheme(theme) }
    }

    /// Drops the draft: its picture is let go, and the page goes back to the theme it was
    /// made from.
    func discardThemeDraft() {
        guard let draft = themeDraft else { return }
        themeDraft = nil
        if let picture = draft.theme.picture { release(picture) }
    }

    /// Renames a user theme; an empty name keeps the one it has.
    func renameTheme(id: UUID, to name: String) {
        guard let name = UserTheme.normalizedName(name) else { return }
        themeWrites.flush()
        // The selected theme's copy has its edits not yet in the list.
        let selected = readerAppearance.themes.userTheme(id: id)
        guard var theme = selected ?? userThemes.first(where: { $0.id == id }) else { return }
        theme.name = name
        if let index = userThemes.firstIndex(where: { $0.id == id }) { userThemes[index] = theme }
        if selected != nil { showSelected(theme) }
        themeWrites.enqueue { [weak self] in await self?.writeUserTheme(theme) }
    }

    /// Deletes a user theme. Where it is the theme in use, the page goes back to the built-in it
    /// was based on, or to the mode's own when it has none (the facade's rule, shown at once
    /// here).
    func deleteTheme(id: UUID) {
        themeWrites.flush()
        let selected = readerAppearance.themes.userTheme(id: id)
        let deleted = userThemes.first { $0.id == id } ?? selected
        userThemes.removeAll { $0.id == id }
        if selected != nil {
            var appearance = readerAppearance
            appearance.themes.remove(id: id, basedOn: deleted?.basedOn)
            showStored(appearance)
        }
        let services = services
        themeWrites.enqueue { await services.deleteUserTheme(id: id) }
    }

    /// The name the name alert offers: "My Theme", then "My Theme 2" … (design-2 §4.1).
    func defaultThemeName() -> String {
        UserTheme.defaultName(taken: userThemes.compactMap(\.name))
    }

    // MARK: - Writes

    /// Shows the selected user theme changed, before it is written.
    private func showSelected(_ theme: UserTheme) {
        var appearance = readerAppearance
        appearance.themes.update(theme)
        showReaderAppearance(appearance)
    }

    /// Shows an appearance the facade will store by itself (a delete's fallback), whose echo
    /// is then not shown over a newer value.
    private func showStored(_ appearance: ReaderAppearance) {
        showReaderAppearance(appearance)
        expectEcho(of: appearance)
    }

    /// Writes a theme to the list, and the appearance's copy when it is a selected one, whose
    /// echo is then expected.
    private func writeUserTheme(_ theme: UserTheme) async {
        if readerAppearance.themes.userTheme(id: theme.id) != nil {
            var stored = readerAppearance
            stored.themes.update(theme)
            expectEcho(of: stored)
        }
        await services.saveUserTheme(theme)
    }

    /// Lets go of a draft's picture: the facade removes its file at once.
    private func release(_ picture: ThemeImage) {
        let services = services
        themeWrites.enqueue { await services.releaseThemeImage(picture) }
    }
}

extension NovelHereServices {
    /// Takes in a picture for a theme's page, no larger than the screen the app is on shows:
    /// the package has no screen to ask. `nativeBounds` is the panel's own pixels, whatever
    /// the orientation and Display Zoom. With no scene connected the picture keeps its size.
    func importThemeImage(from url: URL) async throws(ThemeImageFailure) -> ThemeImage {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let pixels = scene.map { $0.screen.nativeBounds.size }
        return try await importThemeImage(from: url, maxPixels: pixels.map { Int(max($0.width, $0.height)) })
    }
}

extension UserTheme {
    /// The default name of a new theme (design-2 §4.1): `first` ("My Theme") when no name
    /// takes it, else `numbered(n)` ("My Theme 2", "My Theme 3" …) for the smallest n from 2
    /// that no name takes. Names are compared case-insensitively.
    nonisolated static func defaultName(
        taken: some Sequence<String>, first: String, numbered: (Int) -> String
    ) -> String {
        let taken = Set(taken.map(Self.comparable))
        guard taken.contains(comparable(first)) else { return first }
        var number = 2
        while taken.contains(comparable(numbered(number))) { number += 1 }
        return numbered(number)
    }

    /// The default name in the app's language.
    static func defaultName(taken: some Sequence<String>) -> String {
        defaultName(
            taken: taken,
            first: String(localized: "My Theme", comment: "The name the Save Theme alert offers for a new reading theme (我的主题)."),
            numbered: { number in
                String(
                    localized: "My Theme \(number)",
                    comment: "The name the Save Theme alert offers for a new reading theme when “My Theme” is taken: the smallest free number from 2 (我的主题 2).")
            })
    }

    private nonisolated static func comparable(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}
