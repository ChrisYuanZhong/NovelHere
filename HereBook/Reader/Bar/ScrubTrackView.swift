import SwiftUI

/// The stretched center of the reader's bottom bar while a finger scrubs the chapter
/// (design.md §1.5): a small label over a thin line with a solid dot, inside the glass the
/// capsule stretched into. No knob and no tick marks: the finger is not on the dot (it
/// follows the finger's travel), so a glass lens would magnify nothing. The only view that
/// reads `scrubDisplay`, which changes with the finger. VoiceOver has the bar's adjustable
/// item instead.
struct ScrubTrackView: View {
    let reader: ReaderModel

    static let lineHeight: CGFloat = 4
    static let dotSize: CGFloat = 10

    var body: some View {
        let display = reader.scrubDisplay
        VStack(spacing: 3) {
            Text(verbatim: display?.label ?? "")
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // Grows with Dynamic Type up to where the 48-point track still holds it.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            line(display?.dotFraction)
        }
        .padding(.horizontal, ReaderBottomBar.lineInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    /// The line, `.primary` up to the dot and `.tertiary` after it; no dot while the page's
    /// number is not known.
    private func line(_ fraction: Double?) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let x = CGFloat(min(max(fraction ?? 0, 0), 1)) * width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.tertiary)
                    .frame(height: Self.lineHeight)
                if fraction != nil {
                    Capsule()
                        .fill(.primary)
                        .frame(width: max(x, Self.lineHeight), height: Self.lineHeight)
                    Circle()
                        .fill(.primary)
                        .frame(width: Self.dotSize, height: Self.dotSize)
                        .offset(x: x - Self.dotSize / 2)
                }
            }
            .frame(width: width, height: Self.dotSize)
        }
        .frame(height: Self.dotSize)
    }
}
