import CoreModel
import SwiftUI
import UIKit

// The reader's sRGB colours as UIKit and SwiftUI take them, in one place for the pages
// and the sheets.
extension ReaderColor {
    /// The colour in sRGB, for the page surfaces.
    nonisolated var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    /// The colour in sRGB, for the sheets' swatches and pickers.
    var sheetColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }

    /// A picked colour in sRGB. A wide-gamut (Display P3) pick outside sRGB is brought to
    /// its edge.
    init(_ color: Color) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        self.init(red: Double(red), green: Double(green), blue: Double(blue))
    }
}
