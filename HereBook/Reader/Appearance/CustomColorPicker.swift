import CoreModel
import SwiftUI

/// A page color of the user's own (PLAN 4.5 "custom color"), through the system's color
/// picker. The well shows the custom color while it is the theme, else the page's color
/// now, so the picker opens from what is on screen. The text turns dark or light to suit
/// the color (`ReaderPalette`). The picker reports every move of its controls, sixty a
/// second while a finger drags; the page takes the latest one every `applyInterval`, which
/// still follows the finger, and the appearance is saved as often.
struct CustomColorPicker: View {
    let reader: any ReaderNavigating
    @Environment(\.colorScheme) private var colorScheme
    /// The color picked last and not applied yet, and the wait before it is.
    @State private var picked: ReaderColor?
    @State private var applying: Task<Void, Never>?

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
        if case .color = reader.appearance.theme { true } else { false }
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
        var appearance = reader.appearance
        appearance.theme = .color(picked)
        reader.setAppearance(appearance)
    }
}
