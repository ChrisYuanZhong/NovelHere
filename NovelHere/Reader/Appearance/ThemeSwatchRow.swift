import CoreModel
import ImageIO
import Listening
import SwiftUI
import UIKit

/// A row of theme swatches: the five built-ins (PLAN 4.5: 纸张, 羊皮纸, 护眼绿, 深色, 纯黑),
/// or the user's themes under My Themes with the draft last (design-2 §4.4). Each is the
/// page's color, or its picture cropped to the circle, with a sample of its text color on
/// it, the name under it, and a ring round the theme on the page; the draft's ring is
/// dashed. While no theme is picked, the built-in that follows the system (纸张 in light
/// mode, 深色 in dark mode) shows as chosen. The swatches wrap onto a second line at large
/// text sizes rather than scroll out of sight.
///
/// Built-ins are read-only: only a user theme has Rename… and Delete, in a menu its long
/// press shows and as VoiceOver actions; Delete asks first, from the theme's swatch. Choosing
/// is the sheet's (`onSelect`): with a draft it asks for the draft's name first.
struct ThemeSwatchRow: View {
    let themes: [ReaderTheme]
    /// The draft, shown last with a dashed ring (the My Themes row).
    var draft: ThemeDraft?
    /// The theme on the page.
    let inEffect: ReaderTheme
    let onSelect: (ReaderTheme) -> Void
    var onRename: (UserTheme) -> Void = { _ in }
    /// Deletes a user theme, once its Delete is confirmed.
    var onDelete: (UserTheme) -> Void = { _ in }
    @ScaledMetric(relativeTo: .caption) private var columnWidth = 58.0
    /// The theme whose Delete waits for its confirmation.
    @State private var themeToDelete: UserTheme?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: columnWidth), spacing: 4, alignment: .top)], spacing: 12) {
            // By the theme, not its value: the selected user theme's colors change in place
            // while a color is dragged, and its swatch stays (its picture is not read again).
            ForEach(themes, id: \.swatchID) { theme in
                let isSelected = draft == nil && Self.isSame(theme, inEffect)
                let swatch = ThemeSwatch(theme: theme, name: Text(verbatim: Self.title(of: theme)), isSelected: isSelected, isDraft: false)
                Group {
                    if let user = theme.userTheme {
                        // A menu with a primary action, not a context menu: in a form row,
                        // SwiftUI gives the whole row the first swatch's context menu (seen).
                        Menu {
                            UserThemeMenu(theme: user, onRename: onRename, onDelete: { themeToDelete = $0 })
                        } label: {
                            swatch
                        } primaryAction: {
                            onSelect(theme)
                        }
                        .menuStyle(.button)
                        .accessibilityAction(named: Text("Rename…")) { onRename(user) }
                        .accessibilityAction(named: Text("Delete")) { themeToDelete = user }
                        // On the swatch, so that on an iPad the question points at the theme
                        // it is about, not at the sheet.
                        .confirmationDialog(
                            Text("Delete “\(Self.title(of: theme))”?"),
                            isPresented: Binding(
                                get: { themeToDelete?.id == user.id }, set: { if !$0 { themeToDelete = nil } }),
                            titleVisibility: .visible
                        ) {
                            Button("Delete", role: .destructive) { onDelete(user) }
                        }
                    } else {
                        Button {
                            onSelect(theme)
                        } label: {
                            swatch
                        }
                    }
                }
                // Each swatch its own control: in a form row, plain buttons are tapped one by one.
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: Self.title(of: theme)))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            if let draft {
                ThemeSwatch(
                    theme: .user(draft.theme),
                    name: Text("Unsaved", comment: "Caption under the swatch of a theme being made and not named yet; its ring is dashed (未保存)."),
                    isSelected: true, isDraft: true
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Text(
                        "Unsaved theme based on \(Self.title(of: draft.base))",
                        comment: "VoiceOver label of the swatch of a theme being made and not named yet; the built-in theme it is made from (基于“纸张”的未保存主题)."))
                .accessibilityAddTraits(.isSelected)
            }
        }
        .padding(.vertical, 6)
    }

    /// A user theme is the same theme by id: the appearance's copy may be a moment ahead of
    /// the list while it is being edited.
    private static func isSame(_ theme: ReaderTheme, _ inEffect: ReaderTheme) -> Bool {
        if let user = theme.userTheme { return user.id == inEffect.userTheme?.id }
        return theme == inEffect
    }

    /// The theme's name as the sheet shows it. Build 1's unnamed custom theme is "Custom
    /// Color" or "Custom Picture".
    static func title(of theme: ReaderTheme) -> String {
        if let builtIn = theme.builtIn { return title(of: builtIn) }
        guard let user = theme.userTheme else { return "" }
        if let name = user.name { return name }
        return user.picture == nil ? String(localized: "Custom Color") : String(localized: "Custom Picture")
    }

    static func title(of builtIn: BuiltInTheme) -> String {
        switch builtIn {
        case .paper: String(localized: "Paper")
        case .parchment: String(localized: "Parchment")
        case .eyeCareGreen: String(localized: "Eye-Care Green")
        case .dark: String(localized: "Dark")
        case .black: String(localized: "Black")
        }
    }
}

/// A swatch's identity in a row: a built-in by its value, a user theme by its id whatever
/// its colors.
enum ThemeSwatchID: Hashable {
    case builtIn(ReaderTheme)
    case user(UUID)
}

extension ReaderTheme {
    var swatchID: ThemeSwatchID {
        userTheme.map { .user($0.id) } ?? .builtIn(self)
    }
}

/// Rename… and Delete on a user theme's swatch, Delete last; a long press shows them, and
/// VoiceOver has them as actions. Nothing on a built-in.
private struct UserThemeMenu: View {
    let theme: UserTheme
    let onRename: (UserTheme) -> Void
    let onDelete: (UserTheme) -> Void

    var body: some View {
        Button {
            onRename(theme)
        } label: {
            Label {
                Text("Rename…", comment: "Context menu item and VoiceOver action on a user theme's swatch: rename it (重新命名…).")
            } icon: {
                Image(systemName: "pencil")
            }
        }
        Button(role: .destructive) {
            onDelete(theme)
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

/// One theme's swatch. The hairline border keeps a light page color visible on a light
/// sheet (and darkens with Increase Contrast); the ring and the bolder name mark the theme
/// in effect without relying on color alone; a draft's ring is dashed.
///
/// The sheets' marks of what is chosen (this ring, the checkmarks) are in the primary color,
/// not the accent: at a medium detent the sheet's glass takes on the page's color, and on
/// a custom blue page an accent-blue mark vanished (seen in the simulator).
private struct ThemeSwatch: View {
    let theme: ReaderTheme
    let name: Text
    let isSelected: Bool
    let isDraft: Bool
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .body) private var diameter = 44.0
    @Environment(\.displayScale) private var displayScale
    @State private var picture: UIImage?

    var body: some View {
        let palette = theme.palette
        VStack(spacing: 6) {
            Circle()
                .fill(palette.background.sheetColor)
                .overlay {
                    if let picture {
                        Image(uiImage: picture)
                            .resizable()
                            .scaledToFill()
                            .clipShape(.circle)
                    }
                }
                .overlay {
                    Text("Aa", comment: "Sample of the text color on a reader theme's swatch; one Han character in Chinese (文).")
                        .font(.system(size: diameter * 0.38, weight: .medium))
                        .foregroundStyle(palette.text.sheetColor)
                }
                .overlay { Circle().strokeBorder(Color(uiColor: .separator), lineWidth: 1) }
                .frame(width: diameter, height: diameter)
                .padding(4)
                .overlay {
                    if isDraft {
                        Circle().strokeBorder(.primary, style: StrokeStyle(lineWidth: 2.5, dash: [5, 3.5]))
                    } else if isSelected {
                        Circle().strokeBorder(.primary, lineWidth: 3)
                    }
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
        // The text color too: the veil over the picture depends on it.
        .task(id: theme) {
            guard let image = theme.picture, let url = model.services.themeImageURL(image) else {
                picture = nil
                return
            }
            let loaded = await ThemePicturePicker.thumbnail(
                at: url, filling: Int((diameter * displayScale).rounded(.up)), palette: theme.palette)
            if !Task.isCancelled { picture = loaded }
        }
    }
}
