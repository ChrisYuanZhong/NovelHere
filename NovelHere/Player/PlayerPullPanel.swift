import SwiftUI

/// The player's pull (decision 82): the source's glass (the reader bar's capsule, the mini
/// player) grown into the player's panel, under the finger or on a tap, over the whole screen
/// (`PlayerPullGeometry`). It holds the player laid out ahead of time, at the size the real
/// sheet lays it out at and scaled as the floating sheet is drawn, so the pull's first frame
/// has nothing to build and the sheet can take the panel's place where it comes to rest
/// without a jump. Nothing in it acts on a touch, and VoiceOver does not reach it (the bar's
/// swipe is off with VoiceOver).
///
/// Kept by its presenter (in the reader, outside its navigation stack: the player has a
/// stack of its own; over the tab view at the root): hidden, and laid out, while no pull
/// shows.
struct PlayerPullPanel<CapsuleContent: View>: View {
    let pull: PlayerPull
    let screen: CGSize
    /// The sheet a pull presented, hidden until the panel goes.
    var reveal: PlayerSheetReveal?
    /// What the capsule showed, drawn where it stood and fading out with its icons (the
    /// capsule's own is hidden while the panel shows).
    @ViewBuilder var capsule: CapsuleContent

    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // Before anything here is shaped from what it holds.
        let _ = PlayerSheetMemory.restore(for: screen, from: model.defaults)
        // One tree whether a pull shows or not, so the player in it is the one laid out
        // ahead of time.
        PullFrame(top: pull.top ?? 0, drop: pull.drop, met: pull.met) { top, drop, met in
            layers(pull.top == nil ? nil : shapes(met: met), top: top, drop: drop)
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
        // The sheet shows in the update that takes the panel away, so one frame draws the
        // panel and the next the sheet (`PlayerSheetReveal`).
        .background {
            if let reveal {
                SheetCue(isPanelShown: pull.top != nil, reveal: reveal)
            }
        }
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }

    /// The pull's shapes, `met` of the way to the real sheet's where it differs
    /// (`PlayerPull.meeting`).
    private func shapes(met: CGFloat) -> PlayerPullGeometry? {
        guard let geometry = pull.geometry, let meeting = pull.meeting else { return pull.geometry }
        return geometry.toward(meeting, share: met)
    }

    /// The preview's one layout height: the large sheet's, as the reader computes it for the
    /// pull, so the tallest layout fits.
    private func previewHeight(_ geometry: PlayerPullGeometry?) -> CGFloat {
        geometry?.largeHeight ?? PlayerSheetTravel.currentLarge(screenHeight: screen.height) ?? screen.height
    }

    /// The dimming, the panel's glass, the player in it and the capsule's icons; with no
    /// pull (`geometry` nil), only the player, hidden, at the compact height. The panel is
    /// drawn `drop` below its place at `top` (a swiped sheet's, `PlayerPull.drop`).
    private func layers(_ geometry: PlayerPullGeometry?, top: CGFloat, drop: CGFloat) -> some View {
        // The sheet the panel takes the shape of: the pull's, else as one would be now. The
        // preview is laid out at its width (the screen's on an iPhone, an iPad's card's), also
        // while it waits hidden, so a pull's first frame lays nothing out anew.
        let sheet = geometry?.sheet ?? FloatingSheet.current(screen: screen)
        let layoutWidth = sheet.layoutWidth(onScreen: screen.width)
        let rect = geometry?.panel(top: top).offsetBy(dx: 0, dy: drop) ?? CGRect(origin: .zero, size: screen)
        let radius = geometry?.cornerRadius(top: top) ?? 0
        let bottomRadius = geometry?.bottomCornerRadius(top: top) ?? 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: bottomRadius, bottomTrailingRadius: bottomRadius,
            topTrailingRadius: radius, style: .continuous)
        let scale = geometry?.contentScale(top: top) ?? 1
        // Hidden, the player waits halfway down, clear of the status bar: kept at the
        // screen's top, its navigation bar took the status bar's height into its own and
        // its scroll view's inset kept it after the panel moved down, so a close's panel
        // showed the player's column 62 points low (seen, iOS 27.2).
        let previewTop = geometry.map { $0.previewTop(top: top, pixel: 1 / displayScale) + drop } ?? screen.height / 2
        let travel = geometry?.travel(top: top) ?? 0
        return ZStack(alignment: .topLeading) {
            if let geometry {
                geometry.dimColor.opacity(geometry.dim(top: top, drop: drop))
                if geometry.sheet.isCard, geometry.sheetIsModal {
                    cardShadow(shape, rect: rect, strength: travel)
                }
                shape.fill(.clear)
                    .glassOrMaterial(in: shape)
                    .opacity(geometry.glassOpacity(top: top))
                    // The sheet's glass, lighter, as the panel widens to it.
                    .overlay(shape.fill(.white.opacity(
                        PlayerPullLook.glassWash(sheetIsModal: geometry.sheetIsModal, isDark: colorScheme == .dark)
                            * geometry.widening(top: top))))
                    // And darker in the light.
                    .overlay(shape.fill(.black.opacity(
                        PlayerPullLook.glassShade(sheetIsModal: geometry.sheetIsModal, isDark: colorScheme == .dark)
                            * geometry.widening(top: top))))
                    // The player's own background, as the real sheet paints it, coming in as the
                    // layout goes large (`PlayerSheetBackground`).
                    .overlay(shape.fill(PlayerSheetBackground.color.opacity(geometry.backgroundOpacity(top: top))))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            // The player, its top at the panel's, centered, cut by the panel's shape.
            ZStack(alignment: .topLeading) {
                preview(
                    width: layoutWidth, height: previewHeight(geometry), isCard: sheet.isCard, travel: travel,
                    lowered: geometry == nil ? 0 : (previewTop - rect.minY) / scale)
                    // Waiting hidden, it does not tick.
                    .environment(\.isPlayerDrawn, geometry != nil)
                    .scaleEffect(scale, anchor: .top)
                    .offset(x: (screen.width - layoutWidth) / 2, y: previewTop)
                grabber(isCard: sheet.isCard, travel: travel)
                    .scaleEffect(scale, anchor: .top)
                    .offset(x: (screen.width - PlayerPullLook.grabberSize.width) / 2, y: rect.minY + PlayerPullLook.grabberTop * scale)
            }
            .opacity(Double(geometry?.contentOpacity(top: top) ?? 0))
            .mask(alignment: .topLeading) {
                shape.frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
            }
            if let geometry {
                ZStack(alignment: .topLeading) {
                    icons(geometry)
                    capsule
                        .frame(width: geometry.capsule.width, height: geometry.capsule.height)
                        .offset(x: geometry.capsule.minX, y: geometry.capsule.minY)
                }
                .opacity(geometry.iconOpacity(top: top))
            }
        }
    }

    /// The wide shadow an iPad's modal card casts over the dimming at the large height, coming
    /// in with it (`strength`), around the panel's shape and never under its glass
    /// (`PlayerPullLook.cardShadow`).
    private func cardShadow(_ shape: UnevenRoundedRectangle, rect: CGRect, strength: CGFloat) -> some View {
        shape.fill(.black)
            .frame(width: rect.width, height: rect.height)
            .shadow(
                color: .black.opacity(PlayerPullLook.cardShadowOpacity * Double(strength)),
                radius: PlayerPullLook.cardShadowRadius)
            .offset(x: rect.minX, y: rect.minY)
            .frame(width: screen.width, height: screen.height, alignment: .topLeading)
            .mask(alignment: .topLeading) {
                Rectangle()
                    .overlay(alignment: .topLeading) {
                        shape.frame(width: rect.width, height: rect.height)
                            .offset(x: rect.minX, y: rect.minY)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
    }

    /// The full player as the sheet lays it out (`FullPlayerView`, a preview: no side
    /// effects), its layout `travel` of the way from compact to large. It keeps one layout
    /// height, the large one, top-aligned: the panel's shape cuts it where the sheet's edge
    /// would (`travel` makes the layout, not the height).
    /// `lowered`: how far under the panel's top the preview is placed (`previewTop`), in layout
    /// points, taken back here.
    private func preview(
        width: CGFloat, height: CGFloat, isCard: Bool, travel: CGFloat, lowered: CGFloat
    ) -> some View {
        let shift = PlayerSheetBar.shared.shift(screenHeight: screen.height, isCard: isCard)
        return FullPlayerView(
            opening: .compact, screenHeight: screen.height, previewTravel: travel, previewContentShift: shift.content,
            onPreviewBar: { place, margin in
                // As it waits hidden, clear of the status bar, which moves its bar.
                guard pull.top == nil else { return }
                PlayerSheetBar.shared.copyLaidOut(place, systemMargin: margin)
            })
            .frame(width: width, height: height, alignment: .top)
            // The sheet has its bar lower than a navigation stack outside one. Never above where
            // it is placed: on the status bar's edge its bar moves (`previewTop`).
            .offset(y: max(shift.stack - lowered, 0))
            .ignoresSafeArea()
    }

    private func grabber(isCard: Bool, travel: CGFloat) -> some View {
        Capsule()
            .fill(
                isCard
                    ? PlayerPullLook.cardGrabberColor(isDark: colorScheme == .dark, travel: travel)
                    : PlayerPullLook.grabberColor)
            .frame(width: PlayerPullLook.grabberSize.width, height: PlayerPullLook.grabberSize.height)
    }

    /// The capsule's icons where they stood, fading out over the panel's glass.
    private func icons(_ geometry: PlayerPullGeometry) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(geometry.symbols.enumerated()), id: \.offset) { _, symbol in
                Group {
                    switch symbol {
                    case .autoTurn(let running): AutoTurnSymbol(running: running)
                    case .system(let name): Image(systemName: name)
                    }
                }
                    .font(ReaderBottomBar.iconFont)
                    .frame(width: geometry.itemWidth, height: geometry.capsule.height)
            }
        }
        .dynamicTypeSize(.large)
        .offset(x: geometry.capsule.minX, y: geometry.capsule.minY)
    }
}

extension PlayerPullPanel where CapsuleContent == EmptyView {
    /// A panel out of a capsule of symbols (the geometry's), the reader bar's.
    init(pull: PlayerPull, screen: CGSize, reveal: PlayerSheetReveal? = nil) {
        self.init(pull: pull, screen: screen, reveal: reveal) { EmptyView() }
    }
}

/// Shows the hidden sheet from inside the panel's update once the panel is gone: the
/// panel's last frame and the sheet's first are the same frame. A closing sheet goes hidden
/// the same way in the update that shows the panel.
private struct SheetCue: UIViewRepresentable {
    let isPanelShown: Bool
    let reveal: PlayerSheetReveal

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if isPanelShown { reveal.panelShown() } else { reveal.show() }
    }
}

/// Lays the panel out again at every frame while its top (and a close's drop, or the share of
/// the way to the real sheet's shape, `PlayerPull.met`) animates (a release settling), so
/// every part of it follows the one top all the way.
@Animatable
private struct PullFrame<Content: View>: View {
    var top: CGFloat
    var drop: CGFloat
    var met: CGFloat
    let content: (_ top: CGFloat, _ drop: CGFloat, _ met: CGFloat) -> Content

    var body: some View {
        content(top, drop, met)
    }
}

/// The panel's measures and motion, the real sheet's as drawn (`PlayerPullPanel`).
enum PlayerPullLook {
    /// The panel's way to where a released pull settles: an ease out with no overshoot, like
    /// the sheet's spring, that ends at its duration, so the sheet that takes the panel's
    /// place there finds it at rest (a spring's logical end leaves it 1.4% short).
    static let settle = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.4)

    /// A tap's way out of the capsule (the headphones, the mini player): it starts at rest, so
    /// it eases in as well as out; the release's curve, made to carry a finger's speed, put
    /// the panel a fifth of the way up in its first frame (seen, iOS 27.2). It too ends at
    /// its duration.
    static let expand = Animation.timingCurve(0.3, 0, 0.1, 1, duration: 0.5)

    /// The sheet's grabber as drawn at the large height, its top below the sheet's; the
    /// floating sheet draws it at its scale (measured, iPhone 18 Pro, iOS 27.2: 60 by 4
    /// points at large, 57.6 by 3.8 at compact).
    static let grabberSize = CGSize(width: 60, height: 4)
    static let grabberTop: CGFloat = 6

    /// The sheet's grabber is a vibrant fill that keeps about the same contrast over its glass
    /// and over the large background (peaks of 153 levels of 255 over the compact glass's 84
    /// and 118 over the large background's 37 in the dark, measured, iOS 27.2): a white
    /// at this opacity.
    static let grabberColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.38) : UIColor(white: 0, alpha: 0.2)
    })

    /// An iPad's card draws its grabber darker in the light: 181 of 255 over its compact
    /// glass's 239 and 197 over the large background's 255, where the iPhone's black at 0.2
    /// drew 195 over the glass (iPad Air 11-inch simulator, iPadOS 27); the panel's goes from
    /// the one to the other with the layout's `travel`. In the dark the iPhone's matched
    /// within two levels.
    static func cardGrabberColor(isDark: Bool, travel: CGFloat) -> Color {
        isDark ? Color(white: 1, opacity: 0.38) : Color(white: 0, opacity: 0.25 + (0.23 - 0.25) * Double(travel))
    }

    /// The sheet's glass over the reader is a private material a little lighter in the dark than
    /// the public glass the panel draws, and no API gives it or the difference: a white wash
    /// this strong over the panel's glass, coming in as the panel widens, matches it (measured,
    /// iPhone 18 Pro simulator, iOS 27.2: 5 levels of 255 darker without). Over the tab view
    /// they meet with none. (It had 0.045 there in the dark and 0.23 in the light, which made up
    /// for the panel's glass flattened under the hidden modal sheet:
    /// `PlayerSheetReveal.liftPresenter`.)
    static func glassWash(sheetIsModal: Bool, isDark: Bool) -> Double {
        isDark && !sheetIsModal ? 0.02 : 0
    }

    /// The sheet's glass is a little darker than the panel's in the light, on an iPhone and an
    /// iPad alike: a black wash this strong matches it (measured over the reader: 246 of 255
    /// against the sheet's 241, iPhone 18 Pro Max simulator, and 243.5 against 239.3, iPad Air
    /// 11-inch, iOS 27; over the tab view's dimming 230 against 224 at the sheet's top and 231
    /// against 220 at its bottom, the wash between the two).
    static func glassShade(sheetIsModal: Bool, isDark: Bool) -> Double {
        if isDark { return 0 }
        return sheetIsModal ? 0.035 : 0.02
    }

    /// The shadow an iPad's card casts at the large height where it is modal (over the tab view;
    /// over the reader, nonmodal, it casts none), beside its glass's own; at compact the
    /// glass's is all it has: about 17 levels of 255 darker at its edge over the light
    /// dimming, gone some 90 points out (iPad Air 11-inch simulator, iPadOS 27).
    static let cardShadowOpacity: Double = 0.12
    static let cardShadowRadius: CGFloat = 75

    /// The system's dimming under a modal sheet, black at its dimming view's opacity (read,
    /// iOS 27.2: 0.48 in the dark, 0.2 in the light): the panel's over the tab view until this
    /// device's own has been seen (`SheetDimming`), so the first open is matched too.
    static func systemDimming(isDark: Bool) -> SheetDimming {
        SheetDimming(red: 0, green: 0, blue: 0, opacity: isDark ? 0.48 : 0.2)
    }
}
