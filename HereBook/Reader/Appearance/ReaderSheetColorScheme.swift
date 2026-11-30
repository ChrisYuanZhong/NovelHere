import CoreModel
import SwiftUI

extension View {
    /// Sets a reader sheet in the page's light or dark rather than the system's. A sheet at
    /// a medium detent is glass over the page: in the system's dark over a light page (纸张
    /// in dark mode, say) its white text sat on light glass. With the page's own scheme the
    /// sheet's text and glass read the way the page does.
    ///
    /// `preferredColorScheme` applies to the nearest presentation, the sheet, and not to the
    /// reader under it. While no theme is picked the page follows the system, so the scheme
    /// asked for is the system's and nothing goes round in a circle.
    func readerSheetColorScheme(_ reader: any ReaderNavigating) -> some View {
        modifier(ReaderSheetColorScheme(reader: reader))
    }
}

private struct ReaderSheetColorScheme: ViewModifier {
    let reader: any ReaderNavigating
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = reader.appearance.resolvedTheme(systemIsDark: colorScheme == .dark).palette
        content.preferredColorScheme(palette.isDark ? .dark : .light)
    }
}
