import CoreModel
import Listening
import SwiftUI

/// The five named themes (PLAN 4.5: 纸张, 羊皮纸, 护眼绿, 深色, 纯黑) and the user's themes
/// (design-2 §4) as swatches: the page's color with a sample of its text color on it, the
/// name under it, and a ring round the theme in effect. While no theme is picked, the one
/// that follows the system (纸张 in light mode, 深色 in dark mode) shows as chosen. The
/// swatches wrap onto a second line at large text sizes rather than scroll out of sight.
///
/// The user's themes come straight from the facade's list here; the full sheet of
/// design-2 §4.4 (My Themes, drafts, rename and delete) replaces this.
struct ThemeSwatchRow: View {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption) private var columnWidth = 58.0
    @State private var userThemes: [UserTheme] = []

    var body: some View {
        let inEffect = reader.appearance.resolvedTheme(systemIsDark: colorScheme == .dark)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 4, alignment: .top)], spacing: 12) {
            ForEach(ReaderTheme.named + userThemes.map(ReaderTheme.user), id: \.self) { theme in
                let isSelected = Self.isSame(theme, inEffect)
                Button {
                    var appearance = reader.appearance
                    appearance.theme = theme
                    reader.setAppearance(appearance)
                } label: {
                    ThemeSwatch(palette: theme.palette, name: Self.name(of: theme), isSelected: isSelected)
                }
                // Each swatch its own button: in a form row, plain buttons are tapped one by one.
                .buttonStyle(.plain)
                .accessibilityLabel(Self.name(of: theme))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .task {
            for await themes in model.services.userThemes() { userThemes = themes }
        }
    }

    /// A user theme is the same theme by id: the appearance's copy may be a moment ahead of
    /// the list while it is being edited.
    private static func isSame(_ theme: ReaderTheme, _ inEffect: ReaderTheme) -> Bool {
        if let user = theme.userTheme { return user.id == inEffect.userTheme?.id }
        return theme == inEffect
    }

    static func name(of theme: ReaderTheme) -> Text {
        switch theme {
        case .paper: Text("Paper")
        case .parchment: Text("Parchment")
        case .eyeCareGreen: Text("Eye-Care Green")
        case .dark: Text("Dark")
        case .black: Text("Black")
        case .user(let user):
            if let name = user.name {
                Text(verbatim: name)
            } else if user.picture == nil {
                Text("Custom Color")
            } else {
                Text("Custom Picture")
            }
        }
    }
}

/// One theme's swatch. The hairline border keeps a light page color visible on a light
/// sheet (and darkens with Increase Contrast); the ring and the bolder name mark the theme
/// in effect without relying on color alone.
///
/// The sheets' marks of what is chosen (this ring, the checkmarks) are in the primary color,
/// not the accent: at a medium detent the sheet's glass takes on the page's color, and on
/// a custom blue page an accent-blue mark vanished (seen in the simulator).
private struct ThemeSwatch: View {
    let palette: ReaderPalette
    let name: Text
    let isSelected: Bool
    @ScaledMetric(relativeTo: .body) private var diameter = 44.0

    var body: some View {
        VStack(spacing: 6) {
            Circle()
                .fill(palette.background.sheetColor)
                .overlay {
                    Text("Aa", comment: "Sample of the text color on a reader theme's swatch; one Han character in Chinese (文).")
                        .font(.system(size: diameter * 0.38, weight: .medium))
                        .foregroundStyle(palette.text.sheetColor)
                }
                .overlay { Circle().strokeBorder(Color(uiColor: .separator), lineWidth: 1) }
                .frame(width: diameter, height: diameter)
                .padding(4)
                .overlay {
                    if isSelected { Circle().strokeBorder(.primary, lineWidth: 3) }
                }
            name
                .font(.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }
}
