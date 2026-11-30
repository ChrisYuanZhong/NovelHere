import CoreModel
import SwiftUI

extension View {
    /// Sets a reader sheet in the page's light or dark rather than the system's. A sheet at
    /// a medium detent is glass over the page: in the system's dark over a light page (纸张
    /// in dark mode, say) its white text sat on light glass. With the page's own scheme the
    /// sheet's text and glass read the way the page does.
    ///
    /// `preferredColorScheme` applies to the nearest presentation, the sheet. The reader's
    /// cover asks for the page's scheme too, so inside it `colorScheme` is the page's: the
    /// theme is resolved against the system's (`systemColorScheme`, passed in from outside
    /// the cover), and while no theme is picked the scheme asked for is the system's.
    func readerSheetColorScheme(_ reader: any ReaderNavigating) -> some View {
        modifier(ReaderSheetColorScheme(reader: reader))
    }
}

private struct ReaderSheetColorScheme: ViewModifier {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    @Environment(\.systemColorScheme) private var systemColorScheme

    func body(content: Content) -> some View {
        // A theme being made is on the page too (design-2 §4.4), so the sheets follow it.
        let palette = (model.themeDraft.map { ReaderTheme.user($0.theme) }
            ?? reader.appearance.resolvedTheme(systemIsDark: systemColorScheme == .dark)).palette
        content.preferredColorScheme(palette.isDark ? .dark : .light)
    }
}
