import SwiftUI

/// The reader bar's pull (decision 82): the capsule's glass grown into the player's panel
/// under the finger, over the whole reader (`PlayerPullGeometry`). It holds the compact
/// player laid out ahead of time, at the size the real sheet lays it out at and scaled as
/// the floating sheet is drawn, so the pull's first frame has nothing to build and the sheet
/// can take the panel's place where it comes to rest without a jump. Nothing in it acts on
/// a touch, and VoiceOver does not reach it (the bar's swipe is off with VoiceOver).
///
/// Kept in the reader, outside its navigation stack (the player has a stack of its own),
/// while the bars have shown: hidden, and laid out at the compact height, while no pull
/// shows.
struct PlayerPullPanel: View {
    let pull: PlayerPull
    let screen: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // One tree whether a pull shows or not, so the player in it is the one laid out
        // ahead of time.
        PullFrame(top: pull.top ?? 0, fullness: pull.fullness) { top, fullness in
            layers(pull.top == nil ? nil : pull.geometry, top: top, fullness: fullness)
        }
        .frame(width: screen.width, height: screen.height, alignment: .topLeading)
        // Nothing drawn takes a touch (the preview's controls are a picture).
        .allowsHitTesting(false)
        // While the finger is down the bar's gesture has the touch; once it lets go, until the
        // sheet takes the panel's place, the panel looks like the player and touches stop at
        // it (they reached the page and the hidden capsule under it).
        .background {
            Color.clear
                .contentShape(Rectangle())
                .allowsHitTesting(pull.settling != nil)
        }
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    /// The preview's one layout height: the large sheet's, as the reader computes it for the
    /// pull, so the tallest layout fits.
    private var previewHeight: CGFloat {
        pull.geometry?.largeHeight
            ?? PlayerSheetTravel.largeHeight(
                measured: PlayerSheetHeight.rememberedLarge[screen.height], screenHeight: screen.height)
            ?? screen.height
    }

    /// The dimming, the panel's glass, the player in it and the capsule's icons; with no
    /// pull (`geometry` nil), only the player, hidden, at the compact height.
    private func layers(_ geometry: PlayerPullGeometry?, top: CGFloat, fullness: CGFloat) -> some View {
        let rect = geometry?.panel(top: top, fullness: fullness) ?? CGRect(origin: .zero, size: screen)
        let radius = geometry?.cornerRadius(top: top, fullness: fullness) ?? 0
        let bottomRadius = geometry?.bottomCornerRadius(top: top, fullness: fullness) ?? 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: bottomRadius, bottomTrailingRadius: bottomRadius,
            topTrailingRadius: radius, style: .circular)
        let scale = geometry?.contentScale(fullness: fullness) ?? 1
        let previewTop = geometry?.previewTop(top: top, fullness: fullness, pixel: 1 / displayScale) ?? 0
        return ZStack(alignment: .topLeading) {
            if let geometry {
                Color.black.opacity(geometry.dim(top: top))
                shape.fill(.clear)
                    .glassEffect(.regular, in: shape)
                    .overlay(shape.fill(.white.opacity(sheetWash * geometry.widening(top: top))))
                    // The large sheet is opaque: its background comes in as the panel takes its
                    // shape.
                    .overlay(shape.fill(Self.largeBackground.opacity(fullness)))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            // The player, its top at the panel's, centered, cut by the panel's shape.
            ZStack(alignment: .topLeading) {
                preview(width: screen.width, travel: geometry?.travel(top: top, fullness: fullness) ?? 0)
                    .scaleEffect(scale, anchor: .top)
                    .offset(y: previewTop)
                grabber
                    .offset(x: (screen.width - Self.grabberSize.width) / 2, y: rect.minY + Self.grabberTop)
            }
            .opacity(Double(geometry?.contentOpacity(top: top) ?? 0))
            .mask(alignment: .topLeading) {
                shape.frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
            }
            if let geometry {
                icons(geometry)
                    .opacity(geometry.iconOpacity(top: top))
            }
        }
    }

    /// The full player as the sheet lays it out (`FullPlayerView`, a preview: no side
    /// effects), its layout `travel` of the way from compact to large. It keeps one layout
    /// height, the large one, top-aligned: the panel's shape cuts it where the sheet's edge
    /// would (`travel` makes the layout, not the height).
    private func preview(width: CGFloat, travel: CGFloat) -> some View {
        FullPlayerView(opening: .compact, screenHeight: screen.height, isPreview: true, previewTravel: travel)
            // Over a material, as in the sheet: its bordered buttons take the same fills.
            .environment(\.backgroundMaterial, .regular)
            .frame(width: width, height: previewHeight, alignment: .top)
            // The sheet's content is drawn this far below its top.
            .offset(y: Self.contentTop)
            .ignoresSafeArea()
    }

    /// The panel's way to where a released pull settles: an ease out with no overshoot, like
    /// the sheet's spring, that ends at its duration, so the sheet that takes the panel's
    /// place there finds it at rest (a spring's logical end leaves it 1.4% short).
    static let settle = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.4)

    /// The sheet's glass is a little lighter than the capsule's in the dark (6 levels of 255 over
    /// the reader's dark page, measured, iOS 27.2): the panel's glass lightens to it as it
    /// widens.
    private var sheetWash: Double { colorScheme == .dark ? 0.035 : 0 }

    /// The large sheet's background: the system background raised, as under a sheet.
    private static let largeBackground = Color(uiColor: UIColor { traits in
        UIColor.systemBackground.resolvedColor(with: traits.modifyingTraits { $0.userInterfaceLevel = .elevated })
    })

    /// How far below the sheet's top its content is drawn, in layout points: 17 pixels lower
    /// than the preview's at 3x and 0.96 (measured, iPhone 18 Pro, iOS 27.2).
    static let contentTop: CGFloat = 5.9

    /// The sheet's grabber as drawn on the compact sheet (measured, iOS 27.2).
    static let grabberSize = CGSize(width: 36, height: 5)
    static let grabberTop: CGFloat = 5

    private var grabber: some View {
        Capsule()
            .fill(.secondary)
            .frame(width: Self.grabberSize.width, height: Self.grabberSize.height)
    }

    /// The capsule's icons where they stood, fading out over the panel's glass.
    private func icons(_ geometry: PlayerPullGeometry) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(geometry.symbols.enumerated()), id: \.offset) { _, symbol in
                Image(systemName: symbol)
                    .font(ReaderBottomBar.iconFont)
                    .frame(width: geometry.itemWidth, height: geometry.capsule.height)
            }
        }
        .dynamicTypeSize(.large)
        .offset(x: geometry.capsule.minX, y: geometry.capsule.minY)
    }
}

/// Lays the panel out again at every frame while its top animates (a release settling), so
/// every part of it follows the one top all the way.
private struct PullFrame<Content: View>: View, Animatable {
    var top: CGFloat
    var fullness: CGFloat
    let content: (CGFloat, CGFloat) -> Content

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, fullness) }
        set {
            top = newValue.first
            fullness = newValue.second
        }
    }

    var body: some View {
        content(top, fullness)
    }
}
