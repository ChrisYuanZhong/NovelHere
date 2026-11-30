import SwiftUI

extension EnvironmentValues {
    /// The system's light or dark, read outside the reader's full-screen cover and passed
    /// into it (design-2 §9). The cover asks for its page's scheme (`preferredColorScheme`),
    /// so the status bar, the bars and the reader's sheets read the way the page does; inside
    /// it `colorScheme` is then the page's, and whatever resolves the theme ("follow the
    /// system" while none is picked) reads this instead, so nothing goes round in a circle.
    @Entry var systemColorScheme: ColorScheme = .light
}
