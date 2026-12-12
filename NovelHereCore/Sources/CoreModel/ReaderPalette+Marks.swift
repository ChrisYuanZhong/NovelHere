import Foundation

// The colors drawn under and beside a theme's text (PLAN 4.5 sentence highlight, PLAN 10
// accessibility): the sentence read aloud, a search hit, a selection, and the page's quiet
// footer. Each is worked out from the palette rather than laid over it at a fixed opacity,
// so the text keeps WCAG AA's 4.5:1 on every theme, the dark ones and a user's own color
// or picture included; and each is opaque, so the system's Increase Contrast, which used to
// change the yellow under the text, cannot lower it either.
extension ReaderPalette {
    /// What a mark under text is tinted with, and how strongly at most.
    struct Tint {
        let color: ReaderColor
        /// The strongest share of `color` over the page.
        let maximumShare: Double
        /// Below this share the tint is too faint to see on the page.
        let visibleShare: Double
    }

    /// The contrast the marks keep the text at: AA's 4.5:1 and a little over, as the screen
    /// rounds colors to 8 bits.
    public static let markedTextContrast = minimumContrast + 0.1

    /// Behind the sentence being read aloud: the system's yellow as before (35 % over the
    /// page) where the text keeps its contrast, weaker on the dark themes, and a deep yellow
    /// where even a weak one would leave light text too faint.
    public var listeningHighlight: ReaderColor {
        mark([
            Tint(color: ReaderColor(hex: 0xFFCC00), maximumShare: 0.35, visibleShare: 0.2),
            Tint(color: ReaderColor(hex: 0x4D3D00), maximumShare: 0.6, visibleShare: 0.3),
        ])
    }

    /// How much of `listeningHighlight` the paused sentence's mark keeps over the page.
    public static let pausedListeningShare = 0.5

    /// Behind the sentence where listening is paused or stopped (requests-5 decision 40):
    /// `listeningHighlight` at half its strength over the page, which is the same tint at
    /// half its share, so the same hue, lighter on the light themes and less bright on the
    /// dark and picture ones. Halfway between the page and the playing mark, it keeps the
    /// text at least as legible as that mark does; in the rare colors where it would not
    /// (`markedTextContrast`), it fades further toward the page.
    public var pausedListeningHighlight: ReaderColor {
        let playing = listeningHighlight
        let steps = Int((Self.pausedListeningShare * 100).rounded())
        for step in stride(from: steps, through: 1, by: -1) {
            let color = background.mixed(with: playing, share: Double(step) / 100)
            if Self.contrast(text, color) >= Self.markedTextContrast { return color }
        }
        return background
    }

    /// Behind a search hit for a moment after a jump to it: orange, chosen the same way.
    public var searchHighlight: ReaderColor {
        mark([
            Tint(color: ReaderColor(hex: 0xFF9500), maximumShare: 0.45, visibleShare: 0.2),
            Tint(color: ReaderColor(hex: 0x5C2E00), maximumShare: 0.6, visibleShare: 0.3),
        ])
    }

    /// Behind a long-pressed sentence while its menu is up: blue, chosen the same way.
    public var selectionHighlight: ReaderColor {
        mark([
            Tint(color: ReaderColor(hex: 0x007AFF), maximumShare: 0.25, visibleShare: 0.15),
            Tint(color: ReaderColor(hex: 0x002A66), maximumShare: 0.6, visibleShare: 0.3),
        ])
    }

    /// The footer's small text (chapter title, page number): the text color faded toward
    /// the page, but never below 4.5:1; the text color itself under Increase Contrast.
    public func footerText(increasedContrast: Bool) -> ReaderColor {
        guard !increasedContrast else { return text }
        let fadedShare = 0.5
        for step in 0...50 {
            let share = fadedShare + Double(step) / 100
            let color = background.mixed(with: text, share: share)
            if Self.contrast(color, background) >= Self.markedTextContrast { return color }
        }
        return text
    }

    /// The first tint that can be seen at a share keeping the text's contrast; when none can,
    /// the one that stands out more from the page.
    func mark(_ tints: [Tint]) -> ReaderColor {
        var best: (color: ReaderColor, distinctness: Double)?
        for tint in tints {
            guard let share = strongestShare(of: tint) else { continue }
            let color = background.mixed(with: tint.color, share: share)
            if share >= tint.visibleShare { return color }
            let distinctness = Self.contrast(color, background)
            if distinctness > best?.distinctness ?? 0 { best = (color, distinctness) }
        }
        return best?.color ?? background
    }

    /// The largest share of the tint, in hundredths up to its maximum, under which the text
    /// keeps `markedTextContrast`; nil when not even the faintest does.
    private func strongestShare(of tint: Tint) -> Double? {
        let steps = Int((tint.maximumShare * 100).rounded())
        for step in stride(from: steps, through: 1, by: -1) {
            let share = Double(step) / 100
            let color = background.mixed(with: tint.color, share: share)
            if Self.contrast(text, color) >= Self.markedTextContrast { return share }
        }
        return nil
    }
}

extension ReaderColor {
    /// This color with `share` (0...1) of `other` laid over it, as an opaque fill at that
    /// opacity would show it, component by component in sRGB.
    public func mixed(with other: ReaderColor, share: Double) -> ReaderColor {
        let share = min(max(share, 0), 1)
        return ReaderColor(
            red: red + (other.red - red) * share, green: green + (other.green - green) * share,
            blue: blue + (other.blue - blue) * share)
    }
}
