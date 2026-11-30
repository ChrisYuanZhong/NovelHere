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

    /// The snippet with `match` (UTF-16 offsets into it) emphasized; a range that does not
    /// fall inside the snippet leaves it plain.
    static func emphasized(_ snippet: String, match: Range<Int>) -> AttributedString {
        let utf16 = snippet.utf16
        guard match.lowerBound >= 0, match.upperBound <= utf16.count,
              let lower = utf16.index(utf16.startIndex, offsetBy: match.lowerBound, limitedBy: utf16.endIndex)
                  .flatMap({ $0.samePosition(in: snippet) }),
              let upper = utf16.index(utf16.startIndex, offsetBy: match.upperBound, limitedBy: utf16.endIndex)
                  .flatMap({ $0.samePosition(in: snippet) })
        else { return AttributedString(snippet) }
        var matched = AttributedString(snippet[lower..<upper])
        matched.font = .subheadline.bold()
        matched.foregroundColor = .accentColor
        return AttributedString(snippet[..<lower]) + matched + AttributedString(snippet[upper...])
    }
}
