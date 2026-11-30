import CoreModel
import Listening
import SwiftUI

/// A page color of the user's own (PLAN 4.5 "custom color"), through the system's color
/// picker. The well shows the custom color while it is the theme, else the page's color
/// now, so the picker opens from what is on screen. The text turns dark or light to suit
/// the color (`ReaderPalette`). The picker reports every move of its controls, sixty a
/// second while a finger drags; the page takes the latest one every `applyInterval`, which
/// still follows the finger, and the appearance is saved as often.
///
/// The color goes into a user theme (design-2 §4): the selected one is changed in place;
/// while a built-in is in effect, the unnamed custom theme (`UserTheme.legacyID`, build 1's
/// single custom color or picture) takes it, based on that built-in. Drafts and names
/// (design-2 §4.4) replace this.
struct CustomColorPicker: View {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    /// The color picked last and not applied yet, and the wait before it is.
    @State private var picked: ReaderColor?
    @State private var applying: Task<Void, Never>?
    /// The saves of the theme list, one after another in the order they were made.
    @State private var saving: Task<Void, Never>?

    static let applyInterval = Duration.milliseconds(100)

    var body: some View {
        ColorPicker(selection: color, supportsOpacity: false) {
            HStack {
                Text("Custom Color")
                if isInEffect {
                    Spacer()
                    Image(systemName: "checkmark")
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(isInEffect ? .isSelected : [])
    }

    private var isInEffect: Bool {
        if case .color? = reader.appearance.theme?.userTheme?.page { true } else { false }
    }

    private var color: Binding<Color> {
        Binding(
            get: {
                // The color just picked, while it waits: the picker does not jump back.
                (picked ?? reader.appearance.resolvedTheme(systemIsDark: colorScheme == .dark).palette.background)
                    .sheetColor
            },
            set: { color in
                picked = ReaderColor(color)
                guard applying == nil else { return }
                applying = Task {
                    try? await Task.sleep(for: Self.applyInterval)
                    applying = nil
                    apply()
                }
            })
    }

    private func apply() {
        guard let picked else { return }
        self.picked = nil
        let theme = UserTheme.withPage(
            .color(picked), in: reader.appearance, systemIsDark: colorScheme == .dark)
        var appearance = reader.appearance
        appearance.theme = .user(theme)
        reader.setAppearance(appearance)
        let services = model.services
        saving = Task { [previous = saving] in
            await previous?.value
            await services.saveUserTheme(theme)
        }
    }
}

extension UserTheme {
    /// The theme a new page color or picture goes into: the selected user theme with the
    /// new page, or, while a built-in is in effect, the unnamed custom theme with it, based
    /// on that built-in.
    static func withPage(_ page: Page, in appearance: ReaderAppearance, systemIsDark: Bool) -> UserTheme {
        if var selected = appearance.theme?.userTheme {
            selected.page = page
            return selected
        }
        return UserTheme(
            id: UserTheme.legacyID, name: nil, page: page,
            basedOn: appearance.resolvedTheme(systemIsDark: systemIsDark).builtIn)
    }
}
