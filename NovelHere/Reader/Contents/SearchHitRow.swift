import BookLibrary
import SwiftUI

/// One search hit: its snippet with the match in bold and the tint color (bold carries it
/// where color does not, as with Increase Contrast or color blindness).
struct SearchHitRow: View {
    let hit: SearchHit

    var body: some View {
        Text(Self.emphasized(hit.snippet, match: hit.snippetMatch))
            .font(.subheadline)
            .lineLimit(3)
    }

    /// The snippet with `match` (UTF-16 offsets into it) emphasized, widened to whole
    /// characters (a match may end before a combining mark or a variation selector, as the
    /// search compares code units); a range that does not fall inside the snippet leaves it
    /// plain.
    static func emphasized(_ snippet: String, match: Range<Int>) -> AttributedString {
        let units = snippet as NSString
        guard match.lowerBound >= 0, match.upperBound <= units.length,
              let whole = Range(units.rangeOfComposedCharacterSequences(for: NSRange(match)), in: snippet)
        else { return AttributedString(snippet) }
        var matched = AttributedString(snippet[whole])
        matched.font = .subheadline.bold()
        matched.foregroundColor = .accentColor
        return AttributedString(snippet[..<whole.lowerBound]) + matched + AttributedString(snippet[whole.upperBound...])
    }
}
