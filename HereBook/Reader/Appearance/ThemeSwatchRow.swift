import CoreModel
import SwiftUI

/// The five named themes (PLAN 4.5: 纸张, 羊皮纸, 护眼绿, 深色, 纯黑) as swatches: the page's
/// colour with a sample of its text colour on it, the name under it, and a ring round the
/// theme in effect. While no theme is picked, the one that follows the system (纸张 in light
/// mode, 深色 in dark mode) shows as chosen. The swatches wrap onto a second line at large
/// text sizes rather than scroll out of sight.
struct ThemeSwatchRow: View {
    let reader: any ReaderNavigating
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption) private var columnWidth = 58.0

    var body: some View {
        let inEffect = reader.appearance.resolvedTheme(systemIsDark: colorScheme == .dark)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 4, alignment: .top)], spacing: 12) {
            ForEach(ReaderTheme.named, id: \.self) { theme in
                let isSelected = theme == inEffect
                Button {
                    var appearance = reader.appearance
                    appearance.theme = theme
                    reader.setAppearance(appearance)
                } label: {
                    ThemeSwatch(palette: theme.palette, name: Self.name(of: theme), isSelected: isSelected)
                }
                // Each swatch its own button: in a form row, plain buttons are tapped one by one.
                .buttonStyle(.plain)
                .accessibilityLabel(Text(Self.name(of: theme)))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }

    private static func name(of theme: ReaderTheme) -> LocalizedStringKey {
        switch theme {
        case .paper: "Paper"
        case .parchment: "Parchment"
        case .eyeCareGreen: "Eye-Care Green"
        case .dark: "Dark"
        case .black: "Black"
        case .color: "Custom Colour"
        case .image: "Custom Picture"
        }
    }
}

/// One theme's swatch. The hairline border keeps a light page colour visible on a light
/// sheet (and darkens with Increase Contrast); the ring and the bolder name mark the theme
/// in effect without relying on colour alone.
///
/// The sheets' marks of what is chosen (this ring, the checkmarks) are in the primary colour,
/// not the accent: at a medium detent the sheet's glass takes on the page's colour, and on
/// a custom blue page an accent-blue mark vanished (seen in the simulator).
private struct ThemeSwatch: View {
    let palette: ReaderPalette
    let name: LocalizedStringKey
    let isSelected: Bool
    @ScaledMetric(relativeTo: .body) private var diameter = 44.0

    var body: some View {
        VStack(spacing: 6) {
            Circle()
                .fill(palette.background.sheetColor)
                .overlay {
                    Text("Aa", comment: "Sample of the text colour on a reader theme's swatch; one Han character in Chinese (文).")
                        .font(.system(size: diameter * 0.38, weight: .medium))
                        .foregroundStyle(palette.text.sheetColor)
                }
                .overlay { Circle().strokeBorder(Color(uiColor: .separator), lineWidth: 1) }
                .frame(width: diameter, height: diameter)
                .padding(4)
                .overlay {
                    if isSelected { Circle().strokeBorder(.primary, lineWidth: 3) }
                }
            Text(name)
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
