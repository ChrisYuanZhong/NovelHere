import CoreModel
import SwiftUI

/// The page color of the theme on the page (design-2 §4.4 "Page Color", PLAN 4.5 "custom
/// color"), through the system's color picker. It changes the draft, or the selected user
/// theme in place; while a built-in is in effect it starts a draft based on it
/// (`AppModel.editTheme`). The text keeps its automatic contrast unless a text color is
/// set.
struct PageColorPicker: View {
    var body: some View {
        ThemeColorWell(
            title: Text("Page Color", comment: "Appearance sheet: the color picker for the page of the theme on the page (页面颜色)."),
            current: \.background
        ) { theme, color in
            theme.page = .color(color)
        }
    }
}

/// One color of the theme on the page through the system's color picker: the well shows
/// the color on the page now, so the picker opens from what is on screen. The picker
/// reports every move of its controls, sixty a second while a finger drags; the page takes
/// the latest one every `applyInterval`, which still follows the finger, and a user theme
/// changed in place is written at most twice a second (`ThemeWriteQueue`).
struct ThemeColorWell: View {
    let title: Text
    /// The color in the palette of the theme on the page.
    let current: KeyPath<ReaderPalette, ReaderColor>
    let change: (inout UserTheme, ReaderColor) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.systemColorScheme) private var systemColorScheme
    /// The color picked last and not applied yet, and the wait before it is.
    @State private var picked: ReaderColor?
    @State private var applying: Task<Void, Never>?

    static let applyInterval = Duration.milliseconds(100)

    var body: some View {
        ColorPicker(selection: color, supportsOpacity: false) { title }
            // The sheet went (closed from outside, by Open in or another book's reader): a
            // pick still waiting is dropped, or it would start a draft after the sheet has
            // discarded its own, one that no sheet could name or discard.
            .onDisappear {
                applying?.cancel()
                applying = nil
                picked = nil
            }
    }

    private var color: Binding<Color> {
        Binding(
            get: {
                // The color just picked, while it waits: the picker does not jump back.
                (picked ?? model.themeInEffect(systemIsDark: systemColorScheme == .dark).palette[keyPath: current]).sheetColor
            },
            set: { color in
                picked = ReaderColor(color)
                guard applying == nil else { return }
                applying = Task {
                    try? await Task.sleep(for: Self.applyInterval)
                    guard !Task.isCancelled else { return }
                    applying = nil
                    apply()
                }
            })
    }

    private func apply() {
        guard let picked else { return }
        self.picked = nil
        model.editTheme(systemIsDark: systemColorScheme == .dark) { change(&$0, picked) }
    }
}
