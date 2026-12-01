import CoreModel
import UIKit

/// The colors behind marked text on the pages: the sentence read aloud under a search
/// hit's mark, and both under a selection where they meet. Each comes from the theme's
/// palette (`ReaderPalette+Marks`), opaque and chosen so the text on it keeps 4.5:1 on
/// every theme, Increase Contrast included. Where listening is paused, its sentence has the
/// same mark at half strength (requests-5 decision 40).
///
/// On the light themes the sentence's yellow is hardly lighter or darker than the page, so
/// under Differentiate Without Color or Increase Contrast it is also underlined in the
/// text's color, paused or not.
struct ReaderMarkColors: Equatable {
    let listening: UIColor
    let pausedListening: UIColor
    let search: UIColor
    let selection: UIColor
    /// What the sentence read aloud is underlined in, when it is.
    let underline: UIColor

    init(_ palette: ReaderPalette) {
        listening = palette.listeningHighlight.uiColor
        pausedListening = palette.pausedListeningHighlight.uiColor
        search = palette.searchHighlight.uiColor
        selection = palette.selectionHighlight.uiColor
        underline = palette.text.uiColor
    }

    /// The sentence read aloud is underlined as well as tinted.
    static func underlinesListening(in traits: UITraitCollection) -> Bool {
        UIAccessibility.shouldDifferentiateWithoutColor || traits.accessibilityContrast == .high
    }
}
