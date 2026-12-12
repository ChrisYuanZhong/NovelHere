import Foundation
import CoreModel

/// An sRGB color with alpha, 8 bits a channel, as CSS computes it.
struct CSSColor: Sendable, Hashable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
    var alpha: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// 0xRRGGBB, opaque.
    init(hex: UInt32) {
        self.init(red: UInt8((hex >> 16) & 0xFF), green: UInt8((hex >> 8) & 0xFF), blue: UInt8(hex & 0xFF))
    }

    static let black = CSSColor(hex: 0x000000)
    static let white = CSSColor(hex: 0xFFFFFF)
    static let transparent = CSSColor(red: 0, green: 0, blue: 0, alpha: 0)

    var isTransparent: Bool { alpha == 0 }

    /// The color drawn over `background`: what a translucent color looks like on the page.
    func composited(over background: CSSColor) -> CSSColor {
        guard alpha < 255 else { return self }
        let a = Double(alpha) / 255
        func mix(_ top: UInt8, _ bottom: UInt8) -> UInt8 {
            UInt8((Double(top) * a + Double(bottom) * (1 - a)).rounded().clamped(to: 0...255))
        }
        return CSSColor(
            red: mix(red, background.red), green: mix(green, background.green), blue: mix(blue, background.blue))
    }

    /// True when every channel is within `tolerance` of the other color's.
    func isClose(to other: CSSColor, tolerance: Int) -> Bool {
        abs(Int(red) - Int(other.red)) <= tolerance && abs(Int(green) - Int(other.green)) <= tolerance
            && abs(Int(blue) - Int(other.blue)) <= tolerance && abs(Int(alpha) - Int(other.alpha)) <= tolerance
    }

    /// The opaque color of the internal model.
    var readerColor: ReaderColor {
        ReaderColor(hex: UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue))
    }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: Parsing

extension CSSColor {
    /// A color value (CSS Color 4): `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `rgb()`/`rgba()` in
    /// the comma and the space syntax with numbers or percentages, `hsl()`/`hsla()`, the named
    /// colors and `transparent`. `currentColor` and the CSS-wide keywords are the caller's.
    /// Nil for anything else (an unknown name, `#black`, a function with bad arguments).
    static func parse(_ tokens: ArraySlice<CSSToken>) -> CSSColor? {
        let values = tokens.filter { !$0.isWhitespace }
        guard let first = values.first else { return nil }
        switch first {
        case .hash(let digits, _) where values.count == 1:
            return parseHex(digits)
        case .ident(let name) where values.count == 1:
            return named(name.lowercased())
        case .function(let name):
            guard let close = tokens.lastIndex(of: .closeParen),
                  let open = tokens.firstIndex(where: { if case .function = $0 { true } else { false } }),
                  open < close,
                  tokens[tokens.index(after: close)...].allSatisfy(\.isWhitespace)
            else { return nil }
            return parseFunction(name.lowercased(), arguments: tokens[tokens.index(after: open)..<close])
        default:
            return nil
        }
    }

    /// Hex digits without the "#": 3, 4, 6 or 8 of them.
    static func parseHex(_ digits: String) -> CSSColor? {
        let scalars = Array(digits.unicodeScalars)
        guard [3, 4, 6, 8].contains(scalars.count) else { return nil }
        var nibbles: [UInt8] = []
        for scalar in scalars {
            guard let value = UInt8(String(scalar), radix: 16) else { return nil }
            nibbles.append(value)
        }
        if scalars.count <= 4 {
            let channels = nibbles.map { $0 << 4 | $0 }
            return CSSColor(red: channels[0], green: channels[1], blue: channels[2], alpha: channels.count == 4 ? channels[3] : 255)
        }
        let channels = stride(from: 0, to: nibbles.count, by: 2).map { nibbles[$0] << 4 | nibbles[$0 + 1] }
        return CSSColor(red: channels[0], green: channels[1], blue: channels[2], alpha: channels.count == 4 ? channels[3] : 255)
    }

    /// One argument of a color function.
    private enum Component {
        case number(Double)
        case percentage(Double)
        case angle(Double)
        case missing
    }

    /// `rgb(255, 0, 0)`, `rgb(255 0 0 / 50%)`, `hsl(120deg 100% 50%)`, ...
    private static func parseFunction(_ name: String, arguments: ArraySlice<CSSToken>) -> CSSColor? {
        // Split into components; commas and "/" separate, and either syntax is accepted.
        var components: [Component] = []
        var alpha: Component?
        var sawSlash = false
        var commas = 0
        for token in arguments {
            let component: Component
            switch token {
            case .whitespace: continue
            case .comma: commas += 1; continue
            case .delim("/"):
                guard !sawSlash else { return nil }
                sawSlash = true
                continue
            case .number(let value): component = .number(value)
            case .percentage(let value): component = .percentage(value)
            case .dimension(let value, let unit):
                switch unit {
                case "deg": component = .angle(value)
                case "rad": component = .angle(value * 180 / .pi)
                case "grad": component = .angle(value * 0.9)
                case "turn": component = .angle(value * 360)
                default: return nil
                }
            case .ident(let word) where word.lowercased() == "none": component = .missing
            default: return nil
            }
            if sawSlash {
                guard alpha == nil else { return nil }
                alpha = component
            } else {
                components.append(component)
            }
        }
        if !sawSlash, components.count == 4 {
            alpha = components.removeLast()
        }
        guard components.count == 3, commas == 0 || commas == (alpha == nil || sawSlash ? 2 : 3) else { return nil }
        guard let alphaValue = alphaChannel(alpha) else { return nil }

        switch name {
        case "rgb", "rgba":
            var channels: [UInt8] = []
            for component in components {
                switch component {
                case .number(let value): channels.append(channel(value))
                case .percentage(let value): channels.append(channel(value * 255 / 100))
                case .missing: channels.append(0)
                case .angle: return nil
                }
            }
            return CSSColor(red: channels[0], green: channels[1], blue: channels[2], alpha: alphaValue)
        case "hsl", "hsla":
            let hue: Double
            switch components[0] {
            case .number(let value), .angle(let value): hue = value
            case .missing: hue = 0
            case .percentage: return nil
            }
            func fraction(_ component: Component) -> Double? {
                switch component {
                case .percentage(let value), .number(let value): value / 100
                case .missing: 0
                case .angle: nil
                }
            }
            guard let saturation = fraction(components[1]), let lightness = fraction(components[2]) else { return nil }
            return hslColor(hue: hue, saturation: saturation, lightness: lightness, alpha: alphaValue)
        default:
            return nil
        }
    }

    private static func channel(_ value: Double) -> UInt8 {
        guard value.isFinite else { return value > 0 ? 255 : 0 }
        return UInt8(value.rounded().clamped(to: 0...255))
    }

    private static func alphaChannel(_ component: Component?) -> UInt8? {
        switch component {
        case nil: 255
        case .number(let value): channel(value * 255)
        case .percentage(let value): channel(value * 255 / 100)
        case .missing: 0
        case .angle: nil
        }
    }

    /// CSS Color 4 §7.1, `hslToRgb`.
    private static func hslColor(hue: Double, saturation: Double, lightness: Double, alpha: UInt8) -> CSSColor? {
        guard hue.isFinite, saturation.isFinite, lightness.isFinite else { return nil }
        var h = hue.truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        let s = saturation.clamped(to: 0...1)
        let l = lightness.clamped(to: 0...1)
        func f(_ n: Double) -> Double {
            let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
            let a = s * min(l, 1 - l)
            return l - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return CSSColor(red: channel(f(0) * 255), green: channel(f(8) * 255), blue: channel(f(4) * 255), alpha: alpha)
    }

    /// A named color (lowercased name), `transparent` included.
    static func named(_ name: String) -> CSSColor? {
        if name == "transparent" { return .transparent }
        return namedColors[name].map(CSSColor.init(hex:))
    }

    /// CSS Color 4 §6.1, the named colors.
    private static let namedColors: [String: UInt32] = [
        "aliceblue": 0xF0F8FF, "antiquewhite": 0xFAEBD7, "aqua": 0x00FFFF, "aquamarine": 0x7FFFD4,
        "azure": 0xF0FFFF, "beige": 0xF5F5DC, "bisque": 0xFFE4C4, "black": 0x000000,
        "blanchedalmond": 0xFFEBCD, "blue": 0x0000FF, "blueviolet": 0x8A2BE2, "brown": 0xA52A2A,
        "burlywood": 0xDEB887, "cadetblue": 0x5F9EA0, "chartreuse": 0x7FFF00, "chocolate": 0xD2691E,
        "coral": 0xFF7F50, "cornflowerblue": 0x6495ED, "cornsilk": 0xFFF8DC, "crimson": 0xDC143C,
        "cyan": 0x00FFFF, "darkblue": 0x00008B, "darkcyan": 0x008B8B, "darkgoldenrod": 0xB8860B,
        "darkgray": 0xA9A9A9, "darkgreen": 0x006400, "darkgrey": 0xA9A9A9, "darkkhaki": 0xBDB76B,
        "darkmagenta": 0x8B008B, "darkolivegreen": 0x556B2F, "darkorange": 0xFF8C00, "darkorchid": 0x9932CC,
        "darkred": 0x8B0000, "darksalmon": 0xE9967A, "darkseagreen": 0x8FBC8F, "darkslateblue": 0x483D8B,
        "darkslategray": 0x2F4F4F, "darkslategrey": 0x2F4F4F, "darkturquoise": 0x00CED1, "darkviolet": 0x9400D3,
        "deeppink": 0xFF1493, "deepskyblue": 0x00BFFF, "dimgray": 0x696969, "dimgrey": 0x696969,
        "dodgerblue": 0x1E90FF, "firebrick": 0xB22222, "floralwhite": 0xFFFAF0, "forestgreen": 0x228B22,
        "fuchsia": 0xFF00FF, "gainsboro": 0xDCDCDC, "ghostwhite": 0xF8F8FF, "gold": 0xFFD700,
        "goldenrod": 0xDAA520, "gray": 0x808080, "green": 0x008000, "greenyellow": 0xADFF2F,
        "grey": 0x808080, "honeydew": 0xF0FFF0, "hotpink": 0xFF69B4, "indianred": 0xCD5C5C,
        "indigo": 0x4B0082, "ivory": 0xFFFFF0, "khaki": 0xF0E68C, "lavender": 0xE6E6FA,
        "lavenderblush": 0xFFF0F5, "lawngreen": 0x7CFC00, "lemonchiffon": 0xFFFACD, "lightblue": 0xADD8E6,
        "lightcoral": 0xF08080, "lightcyan": 0xE0FFFF, "lightgoldenrodyellow": 0xFAFAD2, "lightgray": 0xD3D3D3,
        "lightgreen": 0x90EE90, "lightgrey": 0xD3D3D3, "lightpink": 0xFFB6C1, "lightsalmon": 0xFFA07A,
        "lightseagreen": 0x20B2AA, "lightskyblue": 0x87CEFA, "lightslategray": 0x778899, "lightslategrey": 0x778899,
        "lightsteelblue": 0xB0C4DE, "lightyellow": 0xFFFFE0, "lime": 0x00FF00, "limegreen": 0x32CD32,
        "linen": 0xFAF0E6, "magenta": 0xFF00FF, "maroon": 0x800000, "mediumaquamarine": 0x66CDAA,
        "mediumblue": 0x0000CD, "mediumorchid": 0xBA55D3, "mediumpurple": 0x9370DB, "mediumseagreen": 0x3CB371,
        "mediumslateblue": 0x7B68EE, "mediumspringgreen": 0x00FA9A, "mediumturquoise": 0x48D1CC,
        "mediumvioletred": 0xC71585, "midnightblue": 0x191970, "mintcream": 0xF5FFFA, "mistyrose": 0xFFE4E1,
        "moccasin": 0xFFE4B5, "navajowhite": 0xFFDEAD, "navy": 0x000080, "oldlace": 0xFDF5E6,
        "olive": 0x808000, "olivedrab": 0x6B8E23, "orange": 0xFFA500, "orangered": 0xFF4500,
        "orchid": 0xDA70D6, "palegoldenrod": 0xEEE8AA, "palegreen": 0x98FB98, "paleturquoise": 0xAFEEEE,
        "palevioletred": 0xDB7093, "papayawhip": 0xFFEFD5, "peachpuff": 0xFFDAB9, "peru": 0xCD853F,
        "pink": 0xFFC0CB, "plum": 0xDDA0DD, "powderblue": 0xB0E0E6, "purple": 0x800080,
        "rebeccapurple": 0x663399, "red": 0xFF0000, "rosybrown": 0xBC8F8F, "royalblue": 0x4169E1,
        "saddlebrown": 0x8B4513, "salmon": 0xFA8072, "sandybrown": 0xF4A460, "seagreen": 0x2E8B57,
        "seashell": 0xFFF5EE, "sienna": 0xA0522D, "silver": 0xC0C0C0, "skyblue": 0x87CEEB,
        "slateblue": 0x6A5ACD, "slategray": 0x708090, "slategrey": 0x708090, "snow": 0xFFFAFA,
        "springgreen": 0x00FF7F, "steelblue": 0x4682B4, "tan": 0xD2B48C, "teal": 0x008080,
        "thistle": 0xD8BFD8, "tomato": 0xFF6347, "turquoise": 0x40E0D0, "violet": 0xEE82EE,
        "wheat": 0xF5DEB3, "white": 0xFFFFFF, "whitesmoke": 0xF5F5F5, "yellow": 0xFFFF00,
        "yellowgreen": 0x9ACD32,
    ]

    /// HTML's legacy color attribute (`<font color>`): a CSS color, or bare hex digits as old
    /// documents write them ("ff0000"). Nil for anything else.
    static func parseLegacy(_ value: String) -> CSSColor? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 64 else { return nil }
        if trimmed.lowercased() == "transparent" { return nil }
        if let color = parse(CSSTokenizer.tokenize(trimmed)[...]) { return color }
        if trimmed.utf8.count == 6 || trimmed.utf8.count == 3, let color = parseHex(trimmed) { return color }
        return nil
    }
}
