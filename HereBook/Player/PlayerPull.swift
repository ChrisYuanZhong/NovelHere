import CoreGraphics
import Foundation
import Observation
import OSLog
import QuartzCore
import SwiftUI
import UIKit

/// The reader bar's swipe up (decision 82, as the owner revised it after trying it): a drag
/// that leaves the bar's capsule mainly up pulls the player's panel out of the capsule under
/// the finger. No sheet moves while the finger is down: the capsule's glass becomes the panel
/// (`PlayerPullPanel`), its top under the finger, widening as the scrubber's track does and
/// pushing the chapter buttons off the screen while the capsule's icons fade out and the
/// compact player, laid out ahead of time, fades in inside it; past the compact height it
/// goes on toward the large one, the player's layout opening with it (decision 76). Back down
/// to the bar it closes into the capsule again, the same way backwards. Let go, it settles
/// where the finger's place and speed point (`Target`): back into the capsule, at the compact
/// height or at the large one; at either height the real sheet then takes its place,
/// presented with no animation exactly where the panel came to rest. Between compact and
/// large the panel turns into the large sheet's own shape as it rises (`fullness`), so a
/// finger at the top holds the large sheet itself and letting go there moves nothing.
///
/// A tap on the bar's headphones or on the home screen's mini player plays the same
/// expansion out of it, with no finger (`expand`).
///
/// The bar writes the finger here (`top`); the panel and the bar draw from it; the reader
/// settles it and presents the sheet.
@Observable
@MainActor
final class PlayerPull {
    /// The panel's drawn top on screen while a pull shows (window points); nil otherwise.
    /// A release animates it to where the pull settles.
    var top: CGFloat?
    /// How far below its place at `top` the whole panel is drawn: a sheet swiped down is its
    /// height's shape moved down, and a close's panel starts there, the drop going to none
    /// as the panel goes into the source (`collapse`). None otherwise.
    var drop: CGFloat = 0
    /// The pull's shapes, fixed as it begins; nil with no pull.
    private(set) var geometry: PlayerPullGeometry?
    /// Where the finger let the pull go (nil while it is down or with no pull).
    private(set) var settling: Target?
    /// A finger is pulling now: changed only as a pull begins and ends, so what reads it is
    /// not drawn again at every move.
    private(set) var isDragging = false
    /// Counts the pulls shown, so a time limit set for one never ends the next.
    @ObservationIgnored private var generation = 0

    /// Where a pull let go settles.
    enum Target: Equatable {
        /// Back into the capsule.
        case dismiss
        case compact, large
    }

    var isActive: Bool { geometry != nil }

    /// This pull, for what runs later to tell it from a later one (`isCurrent`): every
    /// `begin`, `expand`, `collapse` and `end` makes a new one.
    var token: Int { generation }

    func isCurrent(_ token: Int) -> Bool {
        generation == token
    }

    func begin(_ geometry: PlayerPullGeometry, top: CGFloat) {
        generation += 1
        self.geometry = geometry
        drop = 0
        settling = nil
        isDragging = true
        self.top = geometry.clampedTop(top)
    }

    /// A tap's expansion: the panel stands where the source is, on its way to `target`'s
    /// top, which the caller animates it to (`top(for:)`). Touches stop at it meanwhile.
    func expand(_ geometry: PlayerPullGeometry, to target: Target) {
        generation += 1
        self.geometry = geometry
        drop = 0
        settling = target
        isDragging = false
        top = geometry.capsule.minY
    }

    /// The sheet closing (its close button, a swipe down): the panel stands where the sheet
    /// is drawn, `top`, on its way back into the source, which the caller animates it to
    /// (`top(for: .dismiss)`); the sheet goes hidden as the panel shows (`PlayerSheetReveal`).
    /// Touches stop at it meanwhile.
    func collapse(_ geometry: PlayerPullGeometry, from top: CGFloat, drop: CGFloat = 0) {
        generation += 1
        self.geometry = geometry
        settling = .dismiss
        isDragging = false
        self.top = geometry.clampedTop(top)
        self.drop = max(drop, 0)
    }

    func move(to top: CGFloat) {
        guard isDragging, let geometry else { return }
        self.top = geometry.clampedTop(top)
    }

    /// The finger lifted moving `velocity` points a second (positive down): where the pull
    /// settles, and the panel's top there (nil with no pull).
    /// A release that may not close (`closes` false: a touch the system cancelled) settles
    /// at compact where it would have closed.
    func release(velocity: CGFloat, closes: Bool = true) -> (target: Target, top: CGFloat)? {
        guard isDragging, let geometry, let top else { return nil }
        isDragging = false
        var target = geometry.target(top: top, velocity: velocity)
        if !closes, target == .dismiss { target = .compact }
        settling = target
        return (target, geometry.top(for: target))
    }

    /// The pull is over: the bar is itself again, or the sheet has taken the panel's place.
    func end() {
        generation += 1
        top = nil
        drop = 0
        geometry = nil
        settling = nil
        isDragging = false
    }

    /// The panel waits on the system now (a sheet presented, dismissed or moved under it): if
    /// this pull still shows `limit` later, `recover` runs, to end it. Each hand-off counts on
    /// a step the system owes (a presentation, a dismissal, a frame report, a completion that
    /// finds the state it left); one that never came would leave the panel over the page, a
    /// picture taking its touches, and the sheet hidden under it, with nothing to end them.
    func limitHandOff(to limit: Duration = handOffLimit, recover: @escaping @MainActor () -> Void) {
        let pull = generation
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard let self, generation == pull, isActive else { return }
            recover()
        }
    }

    /// Longer than any hand-off takes: the panel's way (half a second at most), the sheet
    /// coming to rest under it (a second at most, `PlayerSheetReveal.sheetSettled`) and a few
    /// frames.
    nonisolated static let handOffLimit: Duration = .seconds(3)

    /// How far ahead a release's speed carries it, in seconds: the system sheet's own
    /// projection is close to a scroll view's normal deceleration over about this long.
    nonisolated static let projection: CGFloat = 0.2
    /// Below this share of the compact height (projected), the pull closes into the capsule.
    nonisolated static let dismissShare: CGFloat = 0.5

    /// Where a pull let go at `height` (a layout height, compact's units), moving `velocity`
    /// layout points a second (positive down), settles. Pure.
    nonisolated static func target(height: CGFloat, velocity: CGFloat, compact: CGFloat, large: CGFloat?) -> Target {
        let projected = height - velocity * projection
        if projected < compact * dismissShare { return .dismiss }
        if let large, large > compact, projected > (compact + large) / 2 { return .large }
        return .compact
    }
}

/// How the floating player sheet is drawn at its compact height and between it and the large
/// one: its content smaller than its layout by `scale`, centered, the content's bottom at
/// `bottom`; its glass from the content's top down to `glassBottom`, into the home indicator's
/// band, its top corners rounded by `cornerRadius` and its bottom ones, concentric with the
/// display's, by `bottomCornerRadius` (as drawn, continuous corners). Read from the real sheet
/// at rest at compact (`learn`; iPhone 18 Pro simulator, iOS 27.2: 386 of 402 points wide,
/// 0.96, the content's bottom 40.6 points above the screen's and the glass's 8, corners of 38
/// and 54 of the sheet's own points, the bottom ones the display's 62 less the 8 points'
/// inset); estimated until then from this device's display corners and home indicator band
/// (`estimate`), never from that simulator's.
///
/// The corners were once fixed at what that simulator showed: on an iPhone 15 Pro, whose
/// display's corners are smaller, the panel's bottom corners then did not fit the display's
/// and changed to the sheet's in one frame as the sheet took its place (the owner, seen).
struct FloatingSheet: Equatable {
    var scale: CGFloat
    var bottom: CGFloat
    var glassBottom: CGFloat
    var cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    /// The content's bottom above the screen's where the window's safe area is not known
    /// (the iPhone 18 Pro's: the glass's inset and its 34-point home indicator band at 0.96).
    nonisolated static let estimatedBottomGap: CGFloat = 40.6
    /// The sheet's inset from the screen's sides and bottom edge, as drawn.
    nonisolated static let estimatedSideInset: CGFloat = 8
    /// The sheet's top corners in its own points, at both heights (iOS 27.2), until the real
    /// sheet's are read (`SheetOutline`).
    nonisolated static let estimatedCornerRadius: CGFloat = 38
    /// The display's corners where they cannot be read (`DisplayCorner`).
    nonisolated static let estimatedDisplayCornerRadius: CGFloat = 62

    /// The sheet's top corners in its own points: the large sheet's as drawn.
    var layoutCornerRadius: CGFloat { cornerRadius / max(scale, 0.01) }
    /// The bottom corners in the sheet's own points.
    var layoutBottomCornerRadius: CGFloat { bottomCornerRadius / max(scale, 0.01) }

    /// The sheet as last seen at rest at compact in this process, by screen height.
    @MainActor static var learned: [CGFloat: FloatingSheet] = [:]
    /// The large sheet's top corners in its own points, as last seen at rest at the large
    /// height in this process, by screen height (`learnLarge`).
    @MainActor static var learnedLargeCornerRadius: [CGFloat: CGFloat] = [:]

    @MainActor static func current(screen: CGSize) -> FloatingSheet {
        learned[screen.height]
            ?? estimate(
                screen: screen, displayCornerRadius: DisplayCorner.radius,
                bottomSafeArea: WindowSafeArea.insets?.bottom)
    }

    /// The sheet as this device would draw it, before it has been seen: inset
    /// `estimatedSideInset` from the screen's sides and bottom edge, its content ending above
    /// the home indicator's band (`bottomSafeArea`, scaled as the sheet is drawn), its bottom
    /// corners concentric with the display's. Pure.
    nonisolated static func estimate(
        screen: CGSize, displayCornerRadius: CGFloat?, bottomSafeArea: CGFloat? = nil
    ) -> FloatingSheet {
        let width = max(screen.width, 1)
        let scale = (width - 2 * estimatedSideInset) / width
        let display = displayCornerRadius ?? estimatedDisplayCornerRadius
        let gap = bottomSafeArea.map { estimatedSideInset + $0 * scale } ?? estimatedBottomGap
        return FloatingSheet(
            scale: scale, bottom: screen.height - gap,
            glassBottom: screen.height - estimatedSideInset,
            cornerRadius: estimatedCornerRadius * scale,
            bottomCornerRadius: max(display - estimatedSideInset, 0) * scale)
    }

    /// Half the gap a resting compact sheet leaves under its content (about 20 points with a
    /// home indicator, 4 without one): a frame ending lower is one sliding in or swiped away,
    /// not one to learn from.
    @MainActor static var learningBand: CGFloat {
        (WindowSafeArea.insets.map { estimatedSideInset + $0.bottom } ?? estimatedBottomGap) / 2
    }

    /// The sheet's content's drawn frame at rest at compact (floating: inset from the
    /// sides), and its glass as UIKit draws it, when it was found (`SheetOutline`). Without
    /// the glass, its inset is the content's own, measured from the sides.
    @MainActor static func learn(frame: CGRect, outline: SheetOutline? = nil, screenHeight: CGFloat) {
        guard frame.minX > 0.5, frame.width > 0, screenHeight > 0 else { return }
        let inset = frame.minX
        let scale = frame.width / (frame.width + 2 * inset)
        let screen = CGSize(width: frame.width + 2 * inset, height: screenHeight)
        let expected = estimate(
            screen: screen, displayCornerRadius: DisplayCorner.radius, bottomSafeArea: WindowSafeArea.insets?.bottom)
        guard isPlausible(bottom: frame.maxY, scale: scale, expected: expected) else { return }
        let display = DisplayCorner.radius ?? estimatedDisplayCornerRadius
        learned[screenHeight] = FloatingSheet(
            scale: scale, bottom: frame.maxY,
            glassBottom: outline?.frame.maxY ?? screenHeight - inset,
            cornerRadius: outline.map { $0.cornerRadius * $0.scale } ?? estimatedCornerRadius * scale,
            bottomCornerRadius: outline.map { $0.bottomCornerRadius * $0.scale } ?? max(display - inset, 0) * scale)
    }

    /// Whether a sheet seen at rest at compact is one to learn: close to where this device
    /// would draw it (`expected`). Each new one replaces the last: a learned bottom used to
    /// only ever move up, so one frame seen above the real rest (the sheet pushed back under
    /// another, scaled) would have shaped every later panel until the app quit; a frame that
    /// far off is not learned at all now. Pure.
    nonisolated static func isPlausible(bottom: CGFloat, scale: CGFloat, expected: FloatingSheet) -> Bool {
        abs(bottom - expected.bottom) <= learningTolerance && abs(scale - expected.scale) <= scaleTolerance
    }

    /// How far a resting sheet's bottom may be from the estimate's (the estimate matches the
    /// iPhone 18 Pro simulator's to a tenth of a point, iOS 27.2) and its scale from the
    /// estimate's (the sheet pushed back under another is drawn about 0.9).
    nonisolated static let learningTolerance: CGFloat = 12
    nonisolated static let scaleTolerance: CGFloat = 0.01

    /// The large sheet's glass at rest: its top corners, which the panel's become as it
    /// reaches the large height (`PlayerPullGeometry.cornerRadius`).
    @MainActor static func learnLarge(outline: SheetOutline, screenHeight: CGFloat) {
        guard screenHeight > 0, outline.cornerRadius > 0, outline.scale > 0.99 else { return }
        learnedLargeCornerRadius[screenHeight] = outline.cornerRadius
    }
}

/// The sheet's glass as UIKit draws it: its frame in window points, and its corners in the
/// sheet's own points, drawn at `scale`.
struct SheetOutline: Equatable {
    var frame: CGRect
    var scale: CGFloat
    var cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    /// The first view up from `view` that rounds its corners: the sheet's clipping view.
    @MainActor static func read(from view: UIView) -> SheetOutline? {
        var current = view.superview
        while let candidate = current {
            let top = candidate.effectiveRadius(corner: .topLeft)
            if top > 0, candidate.bounds.width > 0 {
                let frame = candidate.convert(candidate.bounds, to: nil)
                return SheetOutline(
                    frame: frame, scale: frame.width / candidate.bounds.width, cornerRadius: top,
                    bottomCornerRadius: candidate.effectiveRadius(corner: .bottomLeft))
            }
            current = candidate.superview
        }
        return nil
    }
}

/// The app's window now: the foreground scene's key window (nil before one shows).
@MainActor
enum AppWindow {
    static var current: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.keyWindow, !window.bounds.isEmpty else { return nil }
        return window
    }
}

/// The window's safe area now: the status bar's band above and the home indicator's below,
/// which the sheet's shapes follow before the real sheet has been seen.
@MainActor
enum WindowSafeArea {
    static var insets: UIEdgeInsets? { AppWindow.current?.safeAreaInsets }
}

/// The display's corners' radius, read once from a view concentric with the window.
@MainActor
enum DisplayCorner {
    private static var known: CGFloat?
    #if DEBUG
    private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Player")
    #endif

    static var radius: CGFloat? {
        if let known { return known }
        // A square display reads 0, an answer too; no window yet is none.
        guard let window = AppWindow.current else { return nil }
        let probe = UIView(frame: window.bounds)
        probe.isUserInteractionEnabled = false
        probe.cornerConfiguration = .corners(radius: .containerConcentric())
        window.addSubview(probe)
        defer { probe.removeFromSuperview() }
        // The concentric radius resolves against the window once the probe is laid out in it.
        probe.layoutIfNeeded()
        let radius = max(probe.effectiveRadius(corner: .bottomLeft), 0)
        #if DEBUG
        // (The window's own `effectiveRadius` reads 0: only a concentric view answers.)
        logger.debug("Display corner radius: \(radius, privacy: .public)")
        #endif
        // A display with a home indicator has rounded corners: 0 there is a read the window
        // could not answer yet (the first expand after a launch on an iPhone 15 Pro drew the
        // panel's bottom corners square), not an answer to keep.
        if radius == 0, window.safeAreaInsets.bottom > 0 { return nil }
        known = radius
        return radius
    }
}

/// The pull's shapes in window points, from the capsule to the floating sheet (pure).
///
/// The panel's top is the pull's one value; everything else follows from it. Its `progress`
/// is how far the top has come from the capsule's top to the compact sheet's (0 to 1); over
/// the first 40% of it the panel widens from the capsule to the sheet's width and its
/// corners go from the capsule's to the sheet's, as the scrubber's track opens, and the
/// chapter buttons are pushed out; the capsule's icons fade out over the first quarter and
/// the player fades in from 15% to 60%. Past compact the panel goes from the floating sheet's
/// shape to the large sheet's as its top rises to the large sheet's (`fullness`): full width,
/// down to the screen's bottom edge, its content unscaled, its background opaque; the reader
/// under it dims as under the real sheet (`dim`).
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
    var symbols: [String] = []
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
    /// and its glass, drawn over that dimming, is matched there (`PlayerPullLook.glassWash`).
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
        symbols: [String] = [], itemWidth: CGFloat = 0, systemDimming: SheetDimming? = nil,
        capsuleGlassStays: Bool = false
    ) -> PlayerPullGeometry {
        let compact = PlayerSheetHeight.compact(
            column: PlayerSheetHeight.remembered[dynamicTypeSize] ?? PlayerSheetHeight.estimatedColumn,
            bar: PlayerSheetHeight.bar, screenHeight: screen.height)
        let large = PlayerSheetTravel.largeHeight(
            measured: PlayerSheetHeight.rememberedLarge[screen.height], screenHeight: screen.height,
            inset: PlayerSheetTravel.largeInset) ?? compact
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
    /// its compact height, floating), not landscape, not a form sheet at regular width, and
    /// not an iPad window at compact width, whose sheet the panel was never matched to.
    @MainActor static func isAvailable(
        horizontalSizeClass: UserInterfaceSizeClass?, verticalSizeClass: UserInterfaceSizeClass?
    ) -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass != .regular
            && verticalSizeClass != .compact
    }

    nonisolated static let widenShare: CGFloat = 0.4
    nonisolated static let iconFade: CGFloat = 0.25
    nonisolated static let contentFade: ClosedRange<CGFloat> = 0.15...0.6
    /// The reader's dimming at the large height, under the panel and under the real sheet
    /// alike (the reader's `playerDim`): the system's took the dark page's 37 of 255 down to
    /// about 15 (measured, iOS 27.2), tinted green over the reader's cover, which is why the
    /// reader draws its own.
    nonisolated static let largeDim: CGFloat = 0.6

    /// The panel's drawn top at compact (the floating sheet's).
    var compactTop: CGFloat { sheet.bottom - compactHeight * sheet.scale }
    /// The large sheet's top: its content full height above the bottom safe area.
    var largeTop: CGFloat { screen.height - bottomInset - max(largeHeight, compactHeight) }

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
    /// the real sheet at the same top (the reader's `playerDim`). Pure.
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
        let bottom = Self.lerp(sheet.bottom, screen.height - bottomInset, share)
        return (bottom - top) / max(contentScale(top: top), 0.01)
    }

    /// The share of the widening (the panel's width, its corners, the chapter buttons' push).
    func widening(top: CGFloat) -> CGFloat {
        Self.smoothstep(progress(top: top) / Self.widenShare)
    }

    /// The panel as drawn: its top at `top`; past compact, `fullness` of the way from the
    /// floating sheet's sides and bottom to the large sheet's (the screen's).
    func panel(top: CGFloat) -> CGRect {
        let floating = floatingPanel(top: top)
        let share = fullness(top: top)
        guard share > 0 else { return floating }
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
        let sheetWidth = screen.width * sheet.scale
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

    /// The panel's bottom corners' radius, from the capsule's to the sheet's, then square.
    func bottomCornerRadius(top: CGFloat) -> CGFloat {
        Self.lerp(radius(toward: sheet.bottomCornerRadius, top: top), 0, fullness(top: top))
    }

    private func radius(toward sheetRadius: CGFloat, top: CGFloat) -> CGFloat {
        let rect = floatingPanel(top: top)
        return min(Self.lerp(capsule.height / 2, sheetRadius, widening(top: top)), rect.height / 2, rect.width / 2)
    }

    func iconOpacity(top: CGFloat) -> CGFloat {
        1 - Self.clamp(progress(top: top) / Self.iconFade)
    }

    /// The panel's own glass: where the capsule's glass stays drawn under it, the panel's
    /// comes in as it leaves the capsule, as the capsule's picture goes (glass over the
    /// capsule's glass drew it about 30 of 255 lighter than the capsule, so the panel's first
    /// frame and a close's last stepped, measured, iOS 27.2); else drawn throughout.
    func glassOpacity(top: CGFloat) -> CGFloat {
        capsuleGlassStays ? 1 - iconOpacity(top: top) : 1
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
    /// top (its `playerDim`); the system's, where it dims at compact (the tab view's), with
    /// the share of the sheet's height still on the screen (measured, iOS 27.2: 0.22 with
    /// the compact sheet's top 137 of its 254 points down).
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
        let largeDrawn = screen.height - largeTop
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

    nonisolated static func clamp(_ value: CGFloat) -> CGFloat { min(max(value, 0), 1) }
    nonisolated static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    nonisolated static func smoothstep(_ value: CGFloat) -> CGFloat {
        let t = clamp(value)
        return t * t * (3 - 2 * t)
    }
}

/// The finger's speed at the lift (points a second, positive down), from where it was a
/// tenth of a second before: a finger that stopped before lifting lets go still. (The drag
/// gesture's own `velocity` kept the last move's speed after the finger had stopped for
/// 600 ms, seen in the simulator.) Pure.
struct PullVelocity: Equatable {
    struct Sample: Equatable {
        var y: CGFloat
        var time: TimeInterval
    }

    nonisolated static let window: TimeInterval = 0.1

    private(set) var samples: [Sample] = []

    /// A move of the finger to `y` at `time` (seconds).
    mutating func add(y: CGFloat, at time: TimeInterval) {
        samples.append(Sample(y: y, time: time))
        samples.removeAll { time - $0.time > Self.window }
    }

    /// The speed of a lift at `y` at `time`: from the oldest move within the window before
    /// it; 0 with none.
    func velocity(liftedAt y: CGFloat, time: TimeInterval) -> CGFloat {
        guard let first = samples.first(where: { time - $0.time <= Self.window }), time > first.time else { return 0 }
        return (y - first.y) / CGFloat(time - first.time)
    }
}

/// What decides, outside the presenter's state, whether the player closes back into its
/// source: the presenter hands the sheet's swipe down a new closure as it changes, so the
/// closure never reads these as they were.
struct PlayerCloseEnvironment: Equatable {
    var reduceMotion: Bool
    var horizontalSizeClass: UserInterfaceSizeClass?
    var verticalSizeClass: UserInterfaceSizeClass?
    var dynamicTypeSize: DynamicTypeSize
    var isVoiceOverOn = false
    /// The appearance the panel's dimming is matched to (over the tab view).
    var dimmingAppearance: SheetDimming.Appearance?
}

/// Where a tap's expansion (or a pull) comes out of: the bar's capsule as it stands, with its
/// symbols, leading to trailing, and each one's width; or the home screen's mini player, with
/// none (its own content fades out under the panel).
struct PlayerPullSource: Equatable {
    var frame: CGRect
    var symbols: [String] = []
    var itemWidth: CGFloat = 0
}

/// The next frame on screen. A tap's expansion puts the panel where the source is, then
/// animates it from there: an animation begun before that frame was drawn would start from
/// where the panel last was (the screen's top).
@MainActor
enum DisplayFrame {
    static func next() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DisplayFrameTick(continuation).start()
        }
    }
}

@MainActor
private final class DisplayFrameTick: NSObject {
    private var continuation: CheckedContinuation<Void, Never>?
    private var link: CADisplayLink?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func start() {
        // The link keeps its target (this) until it is invalidated at the tick.
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = FrameRate.range
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        link?.invalidate()
        link = nil
        continuation?.resume()
        continuation = nil
    }
}

/// The system's dimming under a modal sheet, as this device draws it: read from its dimming
/// view while the player sheet rests over the tab view (`PlayerSheetReveal`) and kept for each
/// appearance across launches, the panel dimming the tab view with it. Nothing in the SDK
/// gives it: until this device's has been seen, the panel takes the one measured
/// (`PlayerPullLook.systemDimming`).
struct SheetDimming: Equatable, Codable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double

    /// What the system sets a dimming for: each appearance and contrast has its own.
    struct Appearance: Equatable {
        var isDark: Bool
        var isHighContrast = false
    }

    init(red: Double, green: Double, blue: Double, opacity: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    /// A dimming view's color, resolved; nil for a clear one (a nonmodal sheet's).
    init?(_ color: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha), alpha > 0 else { return nil }
        self.init(red: red, green: green, blue: blue, opacity: alpha)
    }

    /// Its color at full strength: the panel's dimming sets the opacity as the sheet's top goes.
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }

    /// This device's dimming for `appearance` as last seen, else the one measured.
    static func current(for appearance: Appearance, in defaults: UserDefaults) -> SheetDimming {
        remembered(for: appearance, in: defaults) ?? PlayerPullLook.systemDimming(isDark: appearance.isDark)
    }

    static func remembered(for appearance: Appearance, in defaults: UserDefaults) -> SheetDimming? {
        guard let data = defaults.data(forKey: key(for: appearance)) else { return nil }
        return try? JSONDecoder().decode(SheetDimming.self, from: data)
    }

    func remember(for appearance: Appearance, in defaults: UserDefaults) {
        guard opacity > 0, Self.remembered(for: appearance, in: defaults) != self,
              let data = try? JSONEncoder().encode(self)
        else { return }
        defaults.set(data, forKey: Self.key(for: appearance))
    }

    private static func key(for appearance: Appearance) -> String {
        "playerSheet.systemDimming." + (appearance.isDark ? "dark" : "light")
            + (appearance.isHighContrast ? ".highContrast" : "")
    }
}
