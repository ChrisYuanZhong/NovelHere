#if canImport(UIKit)
import UIKit

/// The font and color classes the system's RTF reader puts in an attributed string: UIKit's
/// on iOS, AppKit's on the Mac (where the tests run).
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor

extension UIFont {
    var isBold: Bool { fontDescriptor.symbolicTraits.contains(.traitBold) }
    var isItalic: Bool { fontDescriptor.symbolicTraits.contains(.traitItalic) }
}
#elseif canImport(AppKit)
import AppKit

typealias PlatformFont = NSFont
typealias PlatformColor = NSColor

extension NSFont {
    var isBold: Bool { fontDescriptor.symbolicTraits.contains(.bold) }
    var isItalic: Bool { fontDescriptor.symbolicTraits.contains(.italic) }
}
#endif

import CoreGraphics

enum PlatformText {
    /// A color as 0xRRGGBB. RGB and gray colors keep the numbers the file gave (the RTF
    /// reader tags them with a calibrated color space, and converting would shift every
    /// color it names); other colors are converted to sRGB. Nil when it cannot be read.
    static func rgb(of color: PlatformColor) -> UInt32? {
        let cgColor = color.cgColor
        var components: [CGFloat]
        switch cgColor.colorSpace?.model {
        case .rgb?:
            components = Array((cgColor.components ?? []).prefix(3))
        case .monochrome?:
            guard let gray = cgColor.components?.first else { return nil }
            components = [gray, gray, gray]
        default:
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let converted = cgColor.converted(to: space, intent: .defaultIntent, options: nil)
            else { return nil }
            components = Array((converted.components ?? []).prefix(3))
        }
        guard components.count == 3 else { return nil }
        return components.reduce(UInt32(0)) { value, component in
            let clamped = component.isFinite ? min(max(component, 0), 1) : 0
            return value << 8 | UInt32((clamped * 255).rounded())
        }
    }
}
