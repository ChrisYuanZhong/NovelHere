import SwiftUI
import UIKit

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
///
/// An iPad window at regular width from iPadOS 26 draws the sheet as a card instead
/// (`cardWidth`, `SheetPlacement.isRisingCard`): narrower than the window, centered, unscaled,
/// its glass the content's own, every corner rounded alike, and the same at the large height,
/// only taller (iPad Air 11-inch simulator, iPadOS 27: 580 points wide in either orientation,
/// 20 above the screen's bottom edge, corners of 32; its large top at the safe area's).
struct FloatingSheet: Equatable {
    var scale: CGFloat
    var bottom: CGFloat
    var glassBottom: CGFloat
    var cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    /// The card's drawn width, where the sheet is one (an iPad's); nil where the sheet is the
    /// screen's width at `scale` and goes out to the screen's edges at the large height (an
    /// iPhone's).
    var cardWidth: CGFloat?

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
    /// An iPad's card until the real one is read: its width, its gap above the screen's
    /// bottom edge and its corners (iPad Air 11-inch simulator, iPadOS 27).
    nonisolated static let estimatedCardWidth: CGFloat = 580
    nonisolated static let estimatedCardBottomGap: CGFloat = 20
    nonisolated static let estimatedCardCornerRadius: CGFloat = 32

    /// The sheet is a card here (`cardWidth`).
    var isCard: Bool { cardWidth != nil }

    /// The sheet's drawn width on a screen `screenWidth` wide.
    func width(onScreen screenWidth: CGFloat) -> CGFloat {
        cardWidth ?? screenWidth * scale
    }

    /// The width the sheet lays its content out at, which it draws at `scale`.
    func layoutWidth(onScreen screenWidth: CGFloat) -> CGFloat {
        width(onScreen: screenWidth) / max(scale, 0.01)
    }

    /// The system draws sheets here as cards (`SheetPlacement.isRisingCard`).
    @MainActor static var drawsCards: Bool { SheetPlacement.shared.isRisingCard }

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
        let isCard = drawsCards
        if let learned = learned[screen.height], learned.isCard == isCard { return learned }
        return isCard
            ? estimateCard(screen: screen)
            : estimate(
                screen: screen, displayCornerRadius: DisplayCorner.radius,
                bottomSafeArea: WindowSafeArea.insets?.bottom)
    }

    /// An iPad's card before it has been seen (`estimatedCardWidth` and the rest). Pure.
    nonisolated static func estimateCard(screen: CGSize) -> FloatingSheet {
        let bottom = screen.height - estimatedCardBottomGap
        return FloatingSheet(
            scale: 1, bottom: bottom, glassBottom: bottom, cornerRadius: estimatedCardCornerRadius,
            bottomCornerRadius: estimatedCardCornerRadius, cardWidth: min(estimatedCardWidth, screen.width))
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
    /// `displayCornerRadius` and `bottomSafeArea`: this device's, which tests give as another's.
    @MainActor static func learn(
        frame: CGRect, outline: SheetOutline? = nil, screenHeight: CGFloat,
        displayCornerRadius: CGFloat? = DisplayCorner.radius, bottomSafeArea: CGFloat? = WindowSafeArea.insets?.bottom,
        isCard: Bool = drawsCards
    ) {
        if isCard {
            learnCard(frame: frame, outline: outline, screenHeight: screenHeight)
            return
        }
        guard frame.minX > 0.5, frame.width > 0, screenHeight > 0 else { return }
        let inset = frame.minX
        let scale = frame.width / (frame.width + 2 * inset)
        let screen = CGSize(width: frame.width + 2 * inset, height: screenHeight)
        let expected = estimate(screen: screen, displayCornerRadius: displayCornerRadius, bottomSafeArea: bottomSafeArea)
        guard isPlausible(bottom: frame.maxY, scale: scale, expected: expected) else { return }
        let display = displayCornerRadius ?? estimatedDisplayCornerRadius
        learned[screenHeight] = FloatingSheet(
            scale: scale, bottom: frame.maxY,
            glassBottom: outline?.frame.maxY ?? screenHeight - inset,
            cornerRadius: outline.map { $0.cornerRadius * $0.scale } ?? estimatedCornerRadius * scale,
            bottomCornerRadius: outline.map { $0.bottomCornerRadius * $0.scale } ?? max(display - inset, 0) * scale)
    }

    /// An iPad's card at rest at compact: its frame is its glass, unscaled. One drawn smaller
    /// (pushed back under another sheet) or far from the estimate's bottom is not learned.
    @MainActor private static func learnCard(frame: CGRect, outline: SheetOutline?, screenHeight: CGFloat) {
        guard frame.width > 0, screenHeight > 0 else { return }
        let scale = outline?.scale ?? 1
        let expected = estimateCard(screen: CGSize(width: frame.maxX + frame.minX, height: screenHeight))
        guard isPlausible(bottom: frame.maxY, scale: scale, expected: expected) else { return }
        learned[screenHeight] = FloatingSheet(
            scale: scale, bottom: frame.maxY, glassBottom: outline?.frame.maxY ?? frame.maxY,
            cornerRadius: outline.map { $0.cornerRadius * $0.scale } ?? estimatedCardCornerRadius,
            bottomCornerRadius: outline.map { $0.bottomCornerRadius * $0.scale } ?? estimatedCardCornerRadius,
            cardWidth: outline?.frame.width ?? frame.width)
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

    /// The outline's shape, as drawn, for a layer of its frame's size.
    @MainActor var mask: CALayer {
        let top = cornerRadius * scale, bottom = bottomCornerRadius * scale
        let shape = CAShapeLayer()
        shape.path = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top,
            style: .continuous
        ).path(in: CGRect(origin: .zero, size: frame.size)).cgPath
        return shape
    }

    /// The first view up from `view` that rounds its corners: the sheet's clipping view.
    @MainActor static func read(from view: UIView) -> SheetOutline? {
        var current = view.superview
        while let candidate = current {
            let top = radius(of: candidate, corner: .topLeft)
            if top > 0, candidate.bounds.width > 0 {
                let frame = candidate.convert(candidate.bounds, to: nil)
                return SheetOutline(
                    frame: frame, scale: frame.width / candidate.bounds.width, cornerRadius: top,
                    bottomCornerRadius: radius(of: candidate, corner: .bottomLeft))
            }
            current = candidate.superview
        }
        return nil
    }

    /// `view`'s radius at `corner`: its corner configuration's (iOS 26), else its layer's where
    /// the layer rounds that corner. (`effectiveRadius(corner:)` is in an iOS 26 category the
    /// compiler does not hold to its availability: called on iPadOS 18.6 it threw an
    /// unrecognized selector as the player sheet came, ending the app.)
    @MainActor private static func radius(of view: UIView, corner: UIRectCorner) -> CGFloat {
        if #available(iOS 26, *) { return view.effectiveRadius(corner: corner) }
        let masked: CACornerMask = corner == .topLeft ? .layerMinXMinYCorner : .layerMinXMaxYCorner
        return view.layer.maskedCorners.contains(masked) ? view.layer.cornerRadius : 0
    }
}
