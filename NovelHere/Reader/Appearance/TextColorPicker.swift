import CoreModel
import SwiftUI

/// The text color of the theme on the page (design-2 §4.4 "Text Color"): a color of the
/// user's, or Automatic, dark or light text for contrast with the page (`ReaderPalette`).
/// Automatic shows while a text color is set. A color that reads below 4.5:1 is allowed;
/// the sheet's footer says so.
struct TextColorPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.systemColorScheme) private var systemColorScheme

    var body: some View {
        ThemeColorWell(
            title: Text("Text Color", comment: "Appearance sheet: the color picker for the text of the theme on the page (文字颜色)."),
            current: \.text
        ) { theme, color in
            theme.text = color
        }
        if model.editedTheme(systemIsDark: systemColorScheme == .dark)?.text != nil {
            Button {
                model.editTheme(systemIsDark: systemColorScheme == .dark) { $0.text = nil }
            } label: {
                Text("Automatic")
            }
            // In the primary color: the accent color can be the page's own (a blue page).
            .tint(.primary)
        }
    }
}
