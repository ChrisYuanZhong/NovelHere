import SwiftUI
import UIKit

/// The pull's shapes in window points, from the source (the bar's capsule, the mini player)
/// to the floating sheet (pure).
///
/// The panel's top is the pull's one value; everything else follows from it. Its `progress`
/// is how far the top has come from the capsule's top to the compact sheet's (0 to 1); over
/// the first 40% of it the panel widens from the capsule to the sheet's width and its
/// corners go from the capsule's to the sheet's, as the scrubber's track opens, and the
/// chapter buttons are pushed out; the capsule's icons fade out over the first quarter and
/// the player fades in from 15% to 60%. Past compact the panel goes from the floating sheet's
/// shape to the large sheet's as its top rises to the large sheet's (`fullness`): full width,
/// down to the screen's bottom edge, its content unscaled, its background opaque; the reader
/// under it dims as under the real sheet (`dim`). An iPad's sheet is a card at both heights
/// (`FloatingSheet.cardWidth`): past compact the panel only grows taller.
struct PlayerPullGeometry: Equatable {
    /// The capsule as it stood when the pull began.
    var capsule: CGRect
    var screen: CGSize
    /// The compact and large layout heights (`PlayerSheetHeight`, `PlayerSheetTravel`).
    var compactHeight: CGFloat
    var largeHeight: CGFloat
    var sheet: FloatingSheet
    /// The capsule's symbols, leading to trailing, and each one's width: the panel draws
    /// them over its glass as they fade out (the bar's own are hidden while it pulls).
    var symbols: [PlayerPullSource.Symbol] = []
    var itemWidth: CGFloat = 0
    /// The screen's bottom safe area: the large sheet's content ends above it.
    var bottomInset: CGFloat = 0
    /// The dimming under the panel at the large height: the one under the real sheet there.
    var dimAtLarge: CGFloat = Self.largeDim
    /// The dimming under the panel at the compact height: none over the reader (its sheet is
    /// nonmodal there); the system's over the tab view, whose sheet dims at both heights.
    var dimAtCompact: CGFloat = 0
    /// The dimming's color: the reader's own black, or the system's as this device draws it
    /// over the tab view (`SheetDimming`).
    var dimColor: Color = .black
    /// The sheet is modal here (over the tab view): the system dims under it at both heights,
    /// and its glass, drawn over that dimming, is matched there (`PlayerPullLook.glassShade`).
    var sheetIsModal = false
    /// The large sheet's top corners in its own points, when they have been read; else the
    /// floating sheet's (the same on the iPhone 18 Pro, iOS 27.2).
    var largeCornerRadius: CGFloat?
    /// The capsule's own glass stays drawn under the panel (the tab view's accessory, whose
    /// glass the system draws: only its content can be hidden), where the reader's bar hides
    /// its capsule whole.
    var capsuleGlassStays = false

    /// The shapes for the player sheet's heights as they would be now, the compact one for
    /// `dynamicTypeSize` (as `FullPlayerView` computes them), out of the capsule at `capsule`.
    /// With `systemDimming` the panel dims as the system does under a modal sheet, at both
    /// heights (over the tab view); without, as the reader dims itself.
    @MainActor
    static func forPlayerSheet(
        capsule: CGRect, screen: CGSize, dynamicTypeSize: DynamicTypeSize, bottomInset: CGFloat,
        symbols: [PlayerPullSource.Symbol] = [], itemWidth: CGFloat = 0, systemDimming: SheetDimming? = nil,
        capsuleGlassStays: Bool = false
    ) -> PlayerPullGeometry {
        let compact = PlayerSheetHeight.currentCompact(dynamicTypeSize: dynamicTypeSize, screenHeight: screen.height)
        let large = PlayerSheetTravel.currentLarge(screenHeight: screen.height) ?? compact
        return PlayerPullGeometry(
            capsule: capsule, screen: screen, compactHeight: compact, largeHeight: large,
            sheet: FloatingSheet.current(screen: screen), symbols: symbols, itemWidth: itemWidth,
            bottomInset: bottomInset, dimAtLarge: systemDimming.map { CGFloat($0.opacity) } ?? largeDim,
            dimAtCompact: systemDimming.map { CGFloat($0.opacity) } ?? 0,
            dimColor: systemDimming?.color ?? .black, sheetIsModal: systemDimming != nil,
            largeCornerRadius: FloatingSheet.learnedLargeCornerRadius[screen.height],
            capsuleGlassStays: capsuleGlassStays)
    }

    /// Where the panel stands in for the sheet: an iPhone in portrait (where the sheet has
    /// its compact height, floating), not landscape; and an iPad window at regular width from
    /// iPadOS 26, whose sheet is a card rising from the bottom edge
    /// (`SheetPlacement.isRisingCard`). Not before iPadOS 26, whose sheet there is a card in
    /// the middle of the screen, and not an iPad window at compact width, whose sheet the
    /// panel was never matched to. An iPad's is the window's width class, which a sheet's own
    /// environment does not tell (compact inside every sheet).
    @MainActor static func isAvailable(
        horizontalSizeClass: UserInterfaceSizeClass?, verticalSizeClass: UserInterfaceSizeClass?
    ) -> Bool {
        isAvailable(
            idiom: UIDevice.current.userInterfaceIdiom, horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass, windowWidth: SheetPlacement.shared.windowWidth,
            sheetsRiseFromBottom: SheetPlacement.sheetsRiseFromBottom)
    }

    /// `isAvailable` for a device, its size classes and the window's width class. Pure.
    nonisolated static func isAvailable(
        idiom: UIUserInterfaceIdiom, horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?, windowWidth: UserInterfaceSizeClass?, sheetsRiseFromBottom: Bool
    ) -> Bool {
        switch idiom {
        case .phone: horizontalSizeClass != .regular && verticalSizeClass != .compact
        case .pad: SheetPlacement.isRisingCard(idiom: idiom, windowWidth: windowWidth, sheetsRiseFromBottom: sheetsRiseFromBottom)
        default: false
        }
    }

    nonisolated static let widenShare: CGFloat = 0.4
    nonisolated static let iconFade: CGFloat = 0.25
    nonisolated static let contentFade: ClosedRange<CGFloat> = 0.15...0.6
    /// The reader's dimming at the large height, under the panel and under the real sheet
    /// alike (the reader's `ReaderPlayerDimming`): the system's took the dark page's 37 of
    /// 255 down to about 15 (measured, iOS 27.2), tinted green over the reader's cover, which
    /// is why the reader draws its own.
    nonisolated static let largeDim: CGFloat = 0.6

    /// The panel's drawn top at compact (the floating sheet's).
    var compactTop: CGFloat { sheet.bottom - compactHeight * sheet.scale }
    /// The large sheet's top: its content full height above the bottom safe area (an iPad's
    /// card: above its own bottom, as at compact).
    var largeTop: CGFloat { largeBottom - max(largeHeight, compactHeight) }

    /// The large sheet's content's bottom.
    private var largeBottom: CGFloat { sheet.isCard ? sheet.bottom : screen.height - bottomInset }

    /// The width the panel lays the player out at: the sheet's.
    var layoutWidth: CGFloat { sheet.layoutWidth(onScreen: screen.width) }

    func clampedTop(_ top: CGFloat) -> CGFloat {
        min(max(top, largeTop), capsule.minY)
    }

    /// 0 at the capsule, 1 at compact and above.
    func progress(top: CGFloat) -> CGFloat {
        let span = capsule.minY - compactTop
        guard span > 0 else { return 1 }
        return Self.clamp((capsule.minY - top) / span)
    }

    /// How far the panel has gone from the floating sheet's shape to the large sheet's: 0 at
    /// compact and below, 1 at the large sheet's top, in step with the top between.
    func fullness(top: CGFloat) -> CGFloat {
        Self.sheetShare(top: clampedTop(top), compactTop: compactTop, largeTop: largeTop)
    }

    /// The share of the way from the compact top to the large top that `top` has come (0 at
    /// compact and below, 1 at large): the panel's `fullness`, and the dimming's share under
    /// the real sheet at the same top (the reader's `ReaderPlayerDimming`). Pure.
    nonisolated static func sheetShare(top: CGFloat, compactTop: CGFloat, largeTop: CGFloat) -> CGFloat {
        guard compactTop - largeTop > 0.5 else { return top <= largeTop ? 1 : 0 }
        return clamp((compactTop - top) / (compactTop - largeTop))
    }

    /// The large layout's share between compact and large (`PlayerCollapse.travel`).
    func travel(top: CGFloat) -> CGFloat {
        PlayerCollapse.travel(height: layoutHeight(top: top), compact: compactHeight, large: largeHeight) ?? 0
    }

    /// The player's layout height in the panel: compact while the panel is shorter (the
    /// panel shows its top part), else the content's height as drawn, its bottom and scale
    /// going from the floating sheet's to the large sheet's with `fullness`.
    func layoutHeight(top: CGFloat) -> CGFloat {
        min(max(drawnLayoutHeight(top: top), compactHeight), max(largeHeight, compactHeight))
    }

    private func drawnLayoutHeight(top: CGFloat) -> CGFloat {
        let top = clampedTop(top)
        let share = fullness(top: top)
        let bottom = Self.lerp(sheet.bottom, largeBottom, share)
        return (bottom - top) / max(contentScale(top: top), 0.01)
    }

    /// The share of the widening (the panel's width, its corners, the chapter buttons' push).
    func widening(top: CGFloat) -> CGFloat {
        Self.smoothstep(progress(top: top) / Self.widenShare)
    }

    /// The panel as drawn: its top at `top`; past compact, `fullness` of the way from the
    /// floating sheet's sides and bottom to the large sheet's (the screen's; a card's stay).
    func panel(top: CGFloat) -> CGRect {
        let floating = floatingPanel(top: top)
        let share = fullness(top: top)
        guard share > 0, !sheet.isCard else { return floating }
        let minX = Self.lerp(floating.minX, 0, share)
        let maxX = Self.lerp(floating.maxX, screen.width, share)
        let maxY = Self.lerp(floating.maxY, screen.height, share)
        return CGRect(x: minX, y: floating.minY, width: maxX - minX, height: maxY - floating.minY)
    }

    /// Where the player in the panel is drawn: at the panel's top, but never on the large
    /// sheet's top, which is the status bar's bottom edge. There, as the panel settled to
    /// large, the preview's navigation bar took the status bar's height into its own and
    /// the whole player jumped 16 pt up for the last frames before the sheet came (iPhone
    /// 18 Pro, iOS 27.2: from 62 pt; one pixel lower, it stays put). The sheet takes its
    /// place a pixel higher.
    func previewTop(top: CGFloat, pixel: CGFloat) -> CGFloat {
        max(panel(top: top).minY, largeTop + pixel)
    }

    /// The player's scale in the panel: the floating sheet's, none in the large sheet.
    func contentScale(top: CGFloat) -> CGFloat {
        Self.lerp(sheet.scale, 1, fullness(top: top))
    }

    private func floatingPanel(top: CGFloat) -> CGRect {
        let top = clampedTop(top)
        let p = progress(top: top)
        let w = widening(top: top)
        let sheetWidth = sheet.width(onScreen: screen.width)
        let sheetMinX = (screen.width - sheetWidth) / 2
        let minX = Self.lerp(capsule.minX, sheetMinX, w)
        let maxX = Self.lerp(capsule.maxX, sheetMinX + sheetWidth, w)
        let maxY = max(Self.lerp(capsule.maxY, sheet.glassBottom, p), top + capsule.height)
        return CGRect(x: minX, y: top, width: maxX - minX, height: maxY - top)
    }

    /// The panel's top corners' radius, from the capsule's to the sheet's, then to the large
    /// sheet's (as read, else the floating sheet's own points' radius unscaled); its bottom
    /// ones go square there, the display's own corners rounding them.
    func cornerRadius(top: CGFloat) -> CGFloat {
        Self.lerp(
            radius(toward: sheet.cornerRadius, top: top), largeCornerRadius ?? sheet.layoutCornerRadius,
            fullness(top: top))
    }

    /// The panel's bottom corners' radius, from the capsule's to the sheet's, then square (a
    /// card's stay).
    func bottomCornerRadius(top: CGFloat) -> CGFloat {
        let toward = radius(toward: sheet.bottomCornerRadius, top: top)
        return sheet.isCard ? toward : Self.lerp(toward, 0, fullness(top: top))
    }

    private func radius(toward sheetRadius: CGFloat, top: CGFloat) -> CGFloat {
        let rect = floatingPanel(top: top)
        return min(Self.lerp(capsule.height / 2, sheetRadius, widening(top: top)), rect.height / 2, rect.width / 2)
    }

    /// How much of the player's own opaque background covers the panel's glass: the layout's
    /// `travel`, as in the real sheet. A sheet as wide as the screen is opaque at compact too
    /// (`FloatingSheet.fillsWidth`): the panel is by the time it has widened to it.
    func backgroundOpacity(top: CGFloat) -> CGFloat {
        sheet.fillsWidth ? max(travel(top: top), widening(top: top)) : travel(top: top)
    }

    func iconOpacity(top: CGFloat) -> CGFloat {
        1 - Self.clamp(progress(top: top) / Self.iconFade)
    }

    /// The panel's own glass: where the capsule's glass stays drawn under it, the panel's
    /// comes in as it leaves the capsule, as the capsule's picture goes (glass over the
    /// capsule's glass drew it about 30 of 255 lighter than the capsule, so the panel's first
    /// frame and a close's last stepped, measured, iOS 27.2). An iPhone's goes, with its
    /// shadow and its edge, as the panel's opaque background covers it (`travel`): the
    /// system's large sheet has neither there, and they went in a frame as it took the panel's
    /// place (the owner, seen). Late (the cube), so the page barely shows through the two on
    /// the way. An iPad's card keeps both at the large height.
    func glassOpacity(top: CGFloat) -> CGFloat {
        let own = capsuleGlassStays ? 1 - iconOpacity(top: top) : 1
        guard !sheet.isCard else { return own }
        let travel = travel(top: top)
        return own * (1 - travel * travel * travel)
    }

    func contentOpacity(top: CGFloat) -> CGFloat {
        let p = progress(top: top)
        return Self.clamp((p - Self.contentFade.lowerBound) / (Self.contentFade.upperBound - Self.contentFade.lowerBound))
    }

    /// The dimming under the panel: the compact sheet's coming in as the panel grows out of
    /// the source, then the large sheet's with `fullness`.
    func dim(top: CGFloat) -> CGFloat {
        Self.lerp(dimAtCompact * progress(top: top), dimAtLarge, fullness(top: top))
    }

    /// The dimming under the panel drawn `drop` below its place at `top` (a swiped sheet's,
    /// `PlayerPull.drop`), as under the sheet drawn there: the reader's goes with the sheet's
    /// top (its `ReaderPlayerDimming`); the system's, where it dims at compact (the tab
    /// view's), with the share of the sheet's height still on the screen (measured, iOS 27.2:
    /// 0.22 with the compact sheet's top 137 of its 254 points down).
    func dim(top: CGFloat, drop: CGFloat) -> CGFloat {
        guard dimAtCompact > 0 else { return dim(top: top + drop) }
        let room = screen.height - top
        return dim(top: top) * (room > 0 ? Self.clamp((room - drop) / room) : 0)
    }

    /// Where a pull let go at `top`, moving `velocity` points a second (positive down),
    /// settles: the panel's height in layout points, as the sheet's (`PlayerPull.target`).
    func target(top: CGFloat, velocity: CGFloat) -> PlayerPull.Target {
        let scale = max(contentScale(top: top), 0.01)
        return PlayerPull.target(
            height: drawnLayoutHeight(top: top), velocity: velocity / scale, compact: compactHeight, large: largeHeight)
    }

    /// Where a close's panel starts for a sheet swiped away drawn at `sheet` (window points):
    /// the panel at the height the sheet is laid out at (told by its drawn height), moved
    /// down as far as the finger took the sheet below it (`PlayerPull.drop`). A sheet above
    /// its height's top (let go between the heights) is the panel at its top.
    func swipeStart(sheet: CGRect) -> (top: CGFloat, drop: CGFloat) {
        let compactDrawn = compactHeight * self.sheet.scale
        let largeDrawn = (self.sheet.isCard ? self.sheet.glassBottom : screen.height) - largeTop
        let rest = sheet.height > (compactDrawn + largeDrawn) / 2 ? largeTop : compactTop
        guard sheet.minY > rest else { return (clampedTop(sheet.minY), 0) }
        return (rest, sheet.minY - rest)
    }

    func top(for target: PlayerPull.Target) -> CGFloat {
        switch target {
        case .dismiss: capsule.minY
        case .compact: compactTop
        case .large: largeTop
        }
    }

    // MARK: The real sheet

    /// These shapes with the real sheet's in place of what they were made with: the sheet at
    /// rest at `target`, its content drawn at `frame` and its glass at `outline`. What it does
    /// not show at that height stays (at large an iPhone's shows only its top and its top
    /// corners). Nil where it tells nothing, or nothing the panel would draw otherwise there
    /// (`draws`), so the panel moves only where the sheet that takes its place differs.
    func meeting(
        frame: CGRect, outline: SheetOutline, at target: PlayerPull.Target, floats: Bool = FloatingSheet.sheetsFloat
    ) -> PlayerPullGeometry? {
        // The two are read apart: one of them a passing layout's is no rest to go to.
        guard abs(outline.frame.minY - frame.minY) <= 1, abs(outline.frame.width - frame.width) <= 1 else { return nil }
        var real = self
        if target == .compact || sheet.isCard {
            guard let seen = FloatingSheet.seen(
                frame: frame, outline: outline, screen: screen, bottomSafeArea: bottomInset, guess: sheet, floats: floats)
            else { return nil }
            real.sheet = seen
        }
        switch target {
        case .dismiss:
            return nil
        case .compact:
            real.compactHeight = frame.height / max(real.sheet.scale, 0.01)
        case .large:
            if !sheet.isCard {
                guard abs(frame.minX) <= 0.5, outline.scale > 0.99, outline.cornerRadius > 0 else { return nil }
                real.largeCornerRadius = outline.cornerRadius
            }
            real.largeHeight = real.largeBottom - frame.minY
            guard real.largeHeight > compactHeight else { return nil }
        }
        return draws(as: real, at: target) ? nil : real
    }

    /// Whether the panel at rest at `target` looks the same in both, within half a point.
    private func draws(as other: PlayerPullGeometry, at target: PlayerPull.Target) -> Bool {
        let top = top(for: target), otherTop = other.top(for: target)
        let panel = panel(top: top), otherPanel = other.panel(top: otherTop)
        return [
            (panel.minX, otherPanel.minX), (panel.maxX, otherPanel.maxX), (panel.minY, otherPanel.minY),
            (panel.maxY, otherPanel.maxY), (cornerRadius(top: top), other.cornerRadius(top: otherTop)),
            (bottomCornerRadius(top: top), other.bottomCornerRadius(top: otherTop)),
        ].allSatisfy { abs($0.0 - $0.1) < 0.5 }
    }

    /// These shapes `share` of the way to `other`'s, the same pull's with the real sheet's
    /// (`meeting`).
    func toward(_ other: PlayerPullGeometry, share: CGFloat) -> PlayerPullGeometry {
        guard share > 0 else { return self }
        guard share < 1 else { return other }
        var shape = other
        shape.sheet = sheet.toward(other.sheet, share: share)
        shape.compactHeight = Self.lerp(compactHeight, other.compactHeight, share)
        shape.largeHeight = Self.lerp(largeHeight, other.largeHeight, share)
        if let radius = other.largeCornerRadius {
            shape.largeCornerRadius = Self.lerp(largeCornerRadius ?? sheet.layoutCornerRadius, radius, share)
        }
        return shape
    }

    nonisolated static func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
    nonisolated static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    nonisolated static func smoothstep(_ value: CGFloat) -> CGFloat {
        let t = clamp(value)
        return t * t * (3 - 2 * t)
    }
}
