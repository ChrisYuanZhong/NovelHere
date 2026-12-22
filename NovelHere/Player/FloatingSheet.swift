import SwiftUI
import UIKit

/// How the floating player sheet is drawn at its compact height and between it and the large
/// one: its content smaller than its layout by `scale`, centered, the content's bottom at
/// `bottom`; its glass from the content's top down to `glassBottom`, into the home indicator's
/// band, its top corners rounded by `cornerRadius` and its bottom ones, concentric with the
/// display's, by `bottomCornerRadius` (as drawn, continuous corners).
///
/// All of it is read from the real sheet (`seen`): at rest (`learn`), kept across launches
/// (`PlayerSheetMemory`), and once more hidden under the panel before it takes the panel's
/// place, the panel gliding to it where they differ (`PlayerSheetHandOff.sheetShown`). Only
/// the first pull after an install or a system update has nothing to go by: its first guess
/// (`estimate`) is made from this device's display corners and home indicator band, and from
/// the `estimated` constants for what no API gives before a sheet is on screen.
///
/// The corners were once fixed at what one simulator showed: on an iPhone 15 Pro, whose
/// display's corners are smaller, the panel's bottom corners then did not fit the display's
/// and changed to the sheet's in one frame as the sheet took its place (the owner, seen).
///
/// An iPad window at regular width from iPadOS 26 draws the sheet as a card instead
/// (`cardWidth`, `SheetPlacement.isRisingCard`): narrower than the window, centered, unscaled,
/// its glass the content's own, every corner rounded alike, and the same at the large height,
/// only taller (its large top at the safe area's).
///
/// An iPhone before iOS 26 draws it as wide as the screen instead (`fillsWidth`): opaque,
/// unscaled, square at the bottom, down to the screen's bottom edge at both heights.
struct FloatingSheet: Equatable, Codable {
    var scale: CGFloat
    var bottom: CGFloat
    var glassBottom: CGFloat
    var cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    /// The card's drawn width, where the sheet is one (an iPad's); nil where the sheet is the
    /// screen's width at `scale` and goes out to the screen's edges at the large height (an
    /// iPhone's).
    var cardWidth: CGFloat?
    /// The sheet is as wide as the screen at compact too, and opaque (an iPhone before iOS 26).
    var fillsWidth = false

    /// The sheet's inset from the screen's sides and bottom edge, as drawn: a first guess that
    /// the live sheet replaces (no API gives it before a sheet is on screen).
    nonisolated static let estimatedSideInset: CGFloat = 8
    /// The sheet's top corners in its own points, at both heights: a first guess that the live
    /// sheet replaces.
    nonisolated static let estimatedCornerRadius: CGFloat = 38
    /// The same for a sheet as wide as the screen (`fillsWidth`): a first guess that the live
    /// sheet replaces.
    nonisolated static let estimatedFullWidthCornerRadius: CGFloat = 10
    /// The display's corners while they cannot be read (`DisplayCorner`): a first guess that
    /// the live sheet's own bottom corners replace.
    nonisolated static let estimatedDisplayCornerRadius: CGFloat = 62
    /// An iPad's card's width and corners: first guesses that the live card replaces.
    nonisolated static let estimatedCardWidth: CGFloat = 580
    nonisolated static let estimatedCardCornerRadius: CGFloat = 32
    /// The card's gap above the screen's bottom edge where the window has no bottom safe area
    /// to go by: a first guess that the live card replaces.
    nonisolated static let estimatedCardBottomGap: CGFloat = 20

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

    /// An iPhone's sheet floats at compact, inset from the screen's edges (iOS 26 and later,
    /// as an iPad's rises from the bottom there).
    nonisolated static var sheetsFloat: Bool { SheetPlacement.sheetsRiseFromBottom }

    /// The sheet's top corners in its own points: the large sheet's as drawn.
    var layoutCornerRadius: CGFloat { cornerRadius / max(scale, 0.01) }
    /// The bottom corners in the sheet's own points.
    var layoutBottomCornerRadius: CGFloat { bottomCornerRadius / max(scale, 0.01) }

    /// A shape that can be drawn: every length finite and positive (the bottom corners may be
    /// square, 0). What is kept across launches is held to it (`PlayerSheetMemory`).
    var isUsable: Bool {
        [scale, bottom, glassBottom, cornerRadius, cardWidth ?? 1].allSatisfy { $0.isFinite && $0 > 0 }
            && bottomCornerRadius.isFinite && bottomCornerRadius >= 0
    }

    /// The sheet as last seen at rest at compact, by screen height: in this process, or in an
    /// earlier one (`PlayerSheetMemory.restore`).
    @MainActor static var learned: [CGFloat: FloatingSheet] = [:]
    /// The large sheet's top corners in its own points, as last seen at rest at the large
    /// height, by screen height, as `learned` (`learnLarge`).
    @MainActor static var learnedLargeCornerRadius: [CGFloat: CGFloat] = [:]

    @MainActor static func current(screen: CGSize) -> FloatingSheet {
        let isCard = drawsCards
        if let learned = learned[screen.height], learned.isCard == isCard { return learned }
        return guess(screen: screen, isCard: isCard)
    }

    /// The sheet before it has been seen, for this device as it is now.
    @MainActor private static func guess(screen: CGSize, isCard: Bool) -> FloatingSheet {
        let bottomSafeArea = WindowSafeArea.insets?.bottom
        if isCard { return estimateCard(screen: screen, bottomSafeArea: bottomSafeArea) }
        guard sheetsFloat else {
            return estimateFullWidth(screen: screen, bottomSafeArea: bottomSafeArea)
        }
        return estimate(screen: screen, displayCornerRadius: DisplayCorner.radius, bottomSafeArea: bottomSafeArea)
    }

    /// An iPad's card before it has been seen: above the window's bottom safe area. Pure.
    nonisolated static func estimateCard(screen: CGSize, bottomSafeArea: CGFloat? = nil) -> FloatingSheet {
        let gap = bottomSafeArea.flatMap { $0 > 0 ? $0 : nil } ?? estimatedCardBottomGap
        let bottom = screen.height - gap
        return FloatingSheet(
            scale: 1, bottom: bottom, glassBottom: bottom, cornerRadius: estimatedCardCornerRadius,
            bottomCornerRadius: estimatedCardCornerRadius, cardWidth: min(estimatedCardWidth, screen.width))
    }

    /// An iPhone's sheet before iOS 26, before it has been seen: the screen's width, its
    /// content above the home indicator's band, itself down to the screen's edge. Pure.
    nonisolated static func estimateFullWidth(screen: CGSize, bottomSafeArea: CGFloat? = nil) -> FloatingSheet {
        FloatingSheet(
            scale: 1, bottom: screen.height - (bottomSafeArea ?? 0), glassBottom: screen.height,
            cornerRadius: estimatedFullWidthCornerRadius, bottomCornerRadius: 0, fillsWidth: true)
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
        return FloatingSheet(
            scale: scale, bottom: screen.height - estimatedSideInset - (bottomSafeArea ?? 0) * scale,
            glassBottom: screen.height - estimatedSideInset,
            cornerRadius: estimatedCornerRadius * scale,
            bottomCornerRadius: max(display - estimatedSideInset, 0) * scale)
    }

    /// The real sheet's shape: its content drawn at `frame`, at rest at compact (a card's at
    /// either height), its glass as UIKit draws it (`outline`, when it was found; without it
    /// the inset is the content's own and the corners `guess`'s). Whether it is at rest, and not
    /// pushed back under another sheet, is the caller's to tell (`PlayerSheetReveal.isAtRest`);
    /// nothing here compares it with the guess, so a device unlike any guess teaches its own
    /// shape. Nil for a frame that is no such sheet: off center, past the screen's bottom, or
    /// of a kind the panel does not take here (`floats`: iOS 26 and later, whose sheet at
    /// compact is inset from the sides; before it, as wide as the screen). Pure.
    static func seen(
        frame: CGRect, outline: SheetOutline?, screen: CGSize, bottomSafeArea: CGFloat, guess: FloatingSheet, floats: Bool
    ) -> FloatingSheet? {
        guard screen.width > 0, frame.width > 0, frame.height > 0, abs(frame.midX - screen.width / 2) <= 0.5,
              frame.maxY <= screen.height + 0.5
        else { return nil }
        // The outline is the sheet's own only where it has the content's sides.
        let outline = outline.flatMap { abs($0.frame.minX - frame.minX) <= 1 && abs($0.frame.width - frame.width) <= 1 ? $0 : nil }
        // A floating sheet over a home indicator has rounded bottom corners: 0 there is a read
        // not answered yet, as the display's (`DisplayCorner`).
        let bottomCorner = outline.flatMap { $0.bottomCornerRadius > 0 || bottomSafeArea <= 0 ? $0.bottomCornerRadius : nil }
        let inset = frame.minX
        let seen: FloatingSheet
        if guess.isCard {
            let scale = outline?.scale ?? 1
            seen = FloatingSheet(
                scale: scale, bottom: frame.maxY, glassBottom: outline?.frame.maxY ?? frame.maxY,
                cornerRadius: (outline?.cornerRadius ?? guess.layoutCornerRadius) * scale,
                bottomCornerRadius: (bottomCorner ?? guess.layoutBottomCornerRadius) * scale,
                cardWidth: outline?.frame.width ?? frame.width)
        } else if floats {
            let scale = frame.width / screen.width
            // Laid out narrower than the screen: not a shape the panel can take.
            guard inset > 0.5, abs(frame.width / (outline?.scale ?? scale) - screen.width) <= 1 else { return nil }
            seen = FloatingSheet(
                scale: scale, bottom: frame.maxY, glassBottom: outline?.frame.maxY ?? screen.height - inset,
                cornerRadius: (outline?.cornerRadius ?? guess.layoutCornerRadius) * scale,
                bottomCornerRadius: (bottomCorner ?? guess.layoutBottomCornerRadius) * scale)
        } else {
            guard abs(inset) <= 0.5 else { return nil }
            seen = FloatingSheet(
                scale: 1, bottom: frame.maxY, glassBottom: screen.height,
                cornerRadius: outline?.cornerRadius ?? guess.cornerRadius, bottomCornerRadius: 0, fillsWidth: true)
        }
        return seen.isUsable ? seen : nil
    }

    /// The sheet at rest at compact, its content drawn at `frame` (`seen`), kept for the pulls
    /// to come. Each new one replaces the last. Whether it was one to learn. `guess` and
    /// `bottomSafeArea`: this device's, which tests give as another's.
    @MainActor @discardableResult static func learn(
        frame: CGRect, outline: SheetOutline? = nil, screen: CGSize, guess: FloatingSheet? = nil,
        bottomSafeArea: CGFloat? = nil, floats: Bool = sheetsFloat
    ) -> Bool {
        guard let seen = seen(
            frame: frame, outline: outline, screen: screen,
            bottomSafeArea: bottomSafeArea ?? WindowSafeArea.insets?.bottom ?? 0,
            guess: guess ?? self.guess(screen: screen, isCard: drawsCards), floats: floats)
        else { return false }
        learned[screen.height] = seen
        return true
    }

    /// The large sheet's glass at rest: its top corners, which the panel's become as it
    /// reaches the large height (`PlayerPullGeometry.cornerRadius`).
    @MainActor @discardableResult static func learnLarge(outline: SheetOutline, screenHeight: CGFloat) -> Bool {
        guard screenHeight > 0, outline.cornerRadius.isFinite, outline.cornerRadius > 0, outline.scale > 0.99 else {
            return false
        }
        learnedLargeCornerRadius[screenHeight] = outline.cornerRadius
        return true
    }

    /// This shape `share` of the way to `other`'s, of the same kind. Pure.
    func toward(_ other: FloatingSheet, share: CGFloat) -> FloatingSheet {
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { PlayerPullGeometry.lerp(a, b, share) }
        var shape = other
        shape.scale = lerp(scale, other.scale)
        shape.bottom = lerp(bottom, other.bottom)
        shape.glassBottom = lerp(glassBottom, other.glassBottom)
        shape.cornerRadius = lerp(cornerRadius, other.cornerRadius)
        shape.bottomCornerRadius = lerp(bottomCornerRadius, other.bottomCornerRadius)
        if let cardWidth, let otherWidth = other.cardWidth { shape.cardWidth = lerp(cardWidth, otherWidth) }
        return shape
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
