import CoreModel
import SwiftUI

/// A page colour of the user's own (PLAN 4.5 "custom colour"), through the system's colour
/// picker. The well shows the custom colour while it is the theme, else the page's colour
/// now, so the picker opens from what is on screen. The text turns dark or light to suit
/// the colour (`ReaderPalette`). The picker reports every move of its controls, sixty a
/// second while a finger drags; the page takes the latest one every `applyInterval`, which
/// still follows the finger, and the appearance is saved as often.
struct CustomColourPicker: View {
    let reader: any ReaderNavigating
    @Environment(\.colorScheme) private var colorScheme
    /// The colour picked last and not applied yet, and the wait before it is.
    @State private var picked: ReaderColor?
    @State private var applying: Task<Void, Never>?

    static let applyInterval = Duration.milliseconds(100)

    var body: some View {
        ColorPicker(selection: colour, supportsOpacity: false) {
            HStack {
                Text("Custom Colour")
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
        if case .color = reader.appearance.theme { true } else { false }
    }

    private var colour: Binding<Color> {
        Binding(
            get: {
                // The colour just picked, while it waits: the picker does not jump back.
                (picked ?? reader.appearance.resolvedTheme(systemIsDark: colorScheme == .dark).palette.background)
                    .sheetColor
            },
            set: { colour in
                picked = ReaderColor(colour)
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
        var appearance = reader.appearance
        appearance.theme = .color(picked)
        reader.setAppearance(appearance)
    }
}
