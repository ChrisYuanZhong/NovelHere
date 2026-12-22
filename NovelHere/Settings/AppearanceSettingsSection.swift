import CoreModel
import SwiftUI

/// The app's light or dark, picked in Settings (decision 146).
enum AppColorScheme: String, CaseIterable {
    case system, light, dark

    static let key = "appColorScheme"

    /// What the window asks for; nil follows the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: Text {
        switch self {
        case .system: Text("System", comment: "Settings → Appearance: light or dark as the device is (跟随系统).")
        case .light: Text("Light", comment: "Settings → Appearance: always light (浅色).")
        case .dark: Text("Dark", comment: "Settings → Appearance: always dark (深色); also the reader theme 深色 (PLAN 4.5).")
        }
    }
}

/// Settings' first section (decision 146): the app's light or dark, and the reading screen's
/// theme in each. The themes are the ones the reader's Appearance sheet changes, for the mode the
/// app is in, so each row always names the theme the page has in that mode.
struct AppearanceSettingsSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppColorScheme.key) private var colorScheme = AppColorScheme.system

    var body: some View {
        Section {
            Picker(selection: $colorScheme) {
                ForEach(AppColorScheme.allCases, id: \.self) { $0.title.tag($0) }
            } label: {
                Label("Appearance", systemImage: "circle.lefthalf.filled")
            }
            themePicker(isDark: false) {
                Label {
                    Text("Default Light Theme", comment: "Settings → Appearance: the reading screen's theme in light mode (默认浅色主题).")
                } icon: {
                    Image(systemName: "sun.max")
                }
            }
            themePicker(isDark: true) {
                Label {
                    Text("Default Dark Theme", comment: "Settings → Appearance: the reading screen's theme in dark mode (默认深色主题).")
                } icon: {
                    Image(systemName: "moon")
                }
            }
        } footer: {
            Text(
                "The default themes are for the reading screen. A theme you choose while reading becomes the default for light or dark, whichever is showing.",
                comment: "Settings: footer under Appearance, Default Light Theme and Default Dark Theme (decision 146).")
        }
    }

    private func themePicker(isDark: Bool, @ViewBuilder label: () -> some View) -> some View {
        let picked = model.readerAppearance.themes[isDark: isDark]
        return Picker(selection: Binding(get: { picked.swatchID }, set: { select($0, isDark: isDark) })) {
            Section { names(ReaderTheme.named) }
            let mine = Self.userThemes(model.userThemes, picked: model.readerAppearance.themes)
            if !mine.isEmpty {
                Section("My Themes") { names(mine) }
            }
        } label: {
            label()
        }
    }

    private func names(_ themes: [ReaderTheme]) -> some View {
        ForEach(themes, id: \.swatchID) { theme in
            Text(verbatim: ThemeSwatchRow.title(of: theme)).tag(theme.swatchID)
        }
    }

    private func select(_ id: ThemeSwatchID, isDark: Bool) {
        let themes = ReaderTheme.named + Self.userThemes(model.userThemes, picked: model.readerAppearance.themes)
        guard let theme = themes.first(where: { $0.swatchID == id }) else { return }
        model.selectTheme(theme, isDark: isDark)
    }

    /// The user's themes, with a picked one the list doesn't have yet (it is read after the
    /// appearance at launch), so the picker always has a name for what is picked.
    static func userThemes(_ listed: [UserTheme], picked: ReaderThemes) -> [ReaderTheme] {
        (listed + picked.userThemes.filter { theme in !listed.contains { $0.id == theme.id } }).map(ReaderTheme.user)
    }
}
