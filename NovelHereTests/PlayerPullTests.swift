import CoreGraphics
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import NovelHere

/// The reader bar's swipe up (decision 82): the panel's shapes under the finger, the
/// finger's speed at the lift, and where a let-go pull settles.
struct PlayerPullTests {
    /// The iPhone 18 Pro's shapes (measured, iOS 27.2): the two-item capsule, 106 wide over the
    /// bar, and the floating sheet, 0.96 of the screen's width, its content's bottom 40.6
    /// points up and its glass's 7.3, its corners 38 and 54 of its own points.
    private let geometry = PlayerPullGeometry(
        capsule: CGRect(x: 148, y: 800, width: 106, height: 48), screen: CGSize(width: 402, height: 874),
        compactHeight: 224, largeHeight: 778,
        sheet: FloatingSheet(
            scale: 0.96, bottom: 833.4, glassBottom: 866.7, cornerRadius: 38 * 0.96, bottomCornerRadius: 54 * 0.96),
        bottomInset: 34)

    /// The system's dimming under a sheet over the tab view in the dark, as measured.
    private static let tabViewDim = CGFloat(PlayerPullLook.systemDimming(isDark: true).opacity)

    private func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.01 }

    @Test func theSystemsDimmingIsKeptForEachAppearance() throws {
        let made = TestDefaults.make("PlayerPullTests.dimming")
        defer { TestDefaults.remove(made) }
        let defaults = made.defaults
        let darkAppearance = SheetDimming.Appearance(isDark: true)
        // Before this device's has been seen, the measured one: the first open is dimmed too.
        #expect(SheetDimming.remembered(for: darkAppearance, in: defaults) == nil)
        #expect(SheetDimming.current(for: darkAppearance, in: defaults) == PlayerPullLook.systemDimming(isDark: true))
        let seen = try #require(SheetDimming(UIColor(red: 0.01, green: 0, blue: 0, alpha: 0.5)))
        #expect(near(seen.opacity, 0.5) && near(seen.red, 0.01) && seen.green == 0 && seen.blue == 0)
        seen.remember(for: darkAppearance, in: defaults)
        #expect(SheetDimming.current(for: darkAppearance, in: defaults) == seen)
        // Each appearance and contrast has its own, unseen yet.
        #expect(SheetDimming.remembered(for: .init(isDark: false), in: defaults) == nil)
        #expect(SheetDimming.remembered(for: .init(isDark: true, isHighContrast: true), in: defaults) == nil)
        // A clear dimming view (a nonmodal sheet's) dims nothing, and a dimming caught at 0
        // (faded out) is not kept.
        #expect(SheetDimming(.clear) == nil)
        SheetDimming(red: 0, green: 0, blue: 0, opacity: 0).remember(for: darkAppearance, in: defaults)
        #expect(SheetDimming.current(for: darkAppearance, in: defaults) == seen)
    }

    @Test func thePanelGrowsFromTheCapsuleToTheFloatingSheet() {
        #expect(near(geometry.compactTop, 618.36))
        // The large sheet's real top: its content full height above the bottom safe area.
        #expect(near(geometry.largeTop, 62))
        // At the capsule's top, the panel is the capsule.
        #expect(geometry.panel(top: 800) == geometry.capsule)
        #expect(near(geometry.cornerRadius(top: 800), 24))
        // At compact, it is the floating sheet as drawn.
        let compact = geometry.panel(top: geometry.compactTop)
        #expect(near(compact.minX, 8.04) && near(compact.width, 385.92) && near(compact.maxY, 866.7))
        #expect(near(geometry.cornerRadius(top: geometry.compactTop), 36.48))
        #expect(near(geometry.bottomCornerRadius(top: geometry.compactTop), 51.84))
        // The finger stops it at the capsule below and at the large sheet's top above, so a
        // release there moves nothing.
        #expect(geometry.clampedTop(900) == 800)
        #expect(near(geometry.clampedTop(0), 62))
    }

    @Test func thePanelIsTheLargeSheetAtItsTop() {
        // The large sheet as drawn: full width from 62 down, square at the bottom, unscaled.
        let full = geometry.panel(top: geometry.largeTop)
        #expect(near(full.minX, 0) && near(full.minY, 62) && near(full.width, 402) && near(full.maxY, 874))
        // The large sheet's corners are its own points' unscaled.
        #expect(near(geometry.cornerRadius(top: geometry.largeTop), 38))
        #expect(geometry.bottomCornerRadius(top: geometry.largeTop) == 0)
        #expect(geometry.contentScale(top: geometry.largeTop) == 1)
        #expect(near(geometry.travel(top: geometry.largeTop), 1))
        // At compact and below: the floating sheet's scale, no fullness, no travel.
        #expect(geometry.fullness(top: geometry.compactTop) == 0)
        #expect(near(geometry.contentScale(top: geometry.compactTop), 0.96))
        #expect(geometry.travel(top: geometry.compactTop) == 0)
        // Halfway between, halfway full, and laid out between the heights.
        let middle = (geometry.compactTop + geometry.largeTop) / 2
        #expect(near(geometry.fullness(top: middle), 0.5))
        let half = geometry.layoutHeight(top: middle)
        #expect(half > 224 && half < 778)
        // The player is drawn at the panel's top, but a pixel short of the status bar's edge.
        let pixel: CGFloat = 1 / 3
        #expect(near(geometry.previewTop(top: geometry.largeTop, pixel: pixel), 62 + pixel))
        #expect(geometry.previewTop(top: middle, pixel: pixel) == geometry.panel(top: middle).minY)
        #expect(geometry.previewTop(top: geometry.compactTop, pixel: pixel) == geometry.panel(top: geometry.compactTop).minY)
    }

    @Test func theDimmingUnderThePanelIsTheSheetsThere() {
        #expect(near(geometry.dim(top: geometry.largeTop), PlayerPullGeometry.largeDim))
        var overTabs = geometry
        overTabs.dimAtLarge = Self.tabViewDim
        #expect(near(overTabs.dim(top: geometry.largeTop), 0.48))
        // Over the tab view the system dims at compact too: the panel's dimming comes in as
        // it grows out of the mini player and is the compact sheet's there.
        overTabs.dimAtCompact = Self.tabViewDim
        #expect(overTabs.dim(top: geometry.capsule.minY) == 0)
        #expect(near(overTabs.dim(top: geometry.compactTop), 0.48))
        #expect(near(overTabs.dim(top: geometry.largeTop), 0.48))
        // The reader's share for the real sheet at a top is the panel's fullness there.
        let top: CGFloat = 300
        #expect(near(
            PlayerPullGeometry.sheetShare(top: top, compactTop: geometry.compactTop, largeTop: geometry.largeTop),
            geometry.fullness(top: top)))
    }

    @Test func theSheetIsEstimatedFromTheDisplaysCorners() {
        // The iPhone 18 Pro's display: 62-point corners; the sheet 8 points in, its own
        // corners concentric, drawn at its scale.
        let sheet = FloatingSheet.estimate(screen: CGSize(width: 402, height: 874), displayCornerRadius: 62)
        #expect(near(sheet.scale, 386.0 / 402))
        #expect(near(sheet.cornerRadius, 38 * sheet.scale))
        #expect(near(sheet.bottomCornerRadius, 54 * sheet.scale))
        #expect(near(sheet.layoutBottomCornerRadius, 54) && near(sheet.layoutCornerRadius, 38))
        #expect(sheet.glassBottom == 866)
        // A display with smaller corners (an iPhone 15 Pro's 55) has a sheet with smaller
        // bottom corners: the panel fits its corners, not the simulator's.
        let smaller = FloatingSheet.estimate(screen: CGSize(width: 393, height: 852), displayCornerRadius: 55)
        #expect(near(smaller.layoutBottomCornerRadius, 47))
    }

    @Test func theSheetsBottomFollowsTheHomeIndicatorsBand() {
        // The iPhone 18 Pro's 34-point band at 0.96 and the glass's 8: 40.6 points up, as measured.
        let withBand = FloatingSheet.estimate(
            screen: CGSize(width: 402, height: 874), displayCornerRadius: 62, bottomSafeArea: 34)
        #expect(abs((874 - withBand.bottom) - 40.6) < 0.1)
        // No home indicator: the content ends where the glass does.
        let noBand = FloatingSheet.estimate(
            screen: CGSize(width: 375, height: 667), displayCornerRadius: 0, bottomSafeArea: 0)
        #expect(noBand.bottom == 667 - FloatingSheet.estimatedSideInset)
        #expect(noBand.bottomCornerRadius == 0)
    }

    /// `FloatingSheet.learn` as on an iPhone with iOS 26 or later and a home indicator, whatever
    /// device runs the tests.
    @MainActor @discardableResult static func learn(
        frame: CGRect, outline: SheetOutline? = nil, screenHeight: CGFloat
    ) -> Bool {
        let screen = CGSize(width: 402, height: screenHeight)
        return FloatingSheet.learn(
            frame: frame, outline: outline, screen: screen,
            guess: FloatingSheet.estimate(screen: screen, displayCornerRadius: 62, bottomSafeArea: 34),
            bottomSafeArea: 34, floats: true)
    }

    // MARK: An iPad's card (iPadOS 26 and later)

    /// The iPad Air 11-inch's shapes (measured, iPadOS 27, portrait): its card 580 wide,
    /// centered, 20 points above the screen's bottom edge, unscaled, every corner 32; its
    /// large top 32, the safe area's top.
    private let card = PlayerPullGeometry(
        capsule: CGRect(x: 330, y: 1121, width: 160, height: 48), screen: CGSize(width: 820, height: 1180),
        compactHeight: 225, largeHeight: 1128, sheet: FloatingSheet.estimateCard(screen: CGSize(width: 820, height: 1180)),
        bottomInset: 20)

    @Test func anIPadsCardIsEstimatedAsMeasured() {
        let sheet = FloatingSheet.estimateCard(screen: CGSize(width: 820, height: 1180))
        #expect(sheet.isCard && sheet.scale == 1 && sheet.cardWidth == 580)
        #expect(sheet.bottom == 1160 && sheet.glassBottom == 1160)
        #expect(sheet.cornerRadius == 32 && sheet.bottomCornerRadius == 32)
        // Turned: the same card, centered on the wider screen.
        let turned = FloatingSheet.estimateCard(screen: CGSize(width: 1180, height: 820))
        #expect(turned.cardWidth == 580 && turned.bottom == 800)
        // The player is laid out at the card's width, unscaled; an iPhone's at the screen's.
        #expect(sheet.layoutWidth(onScreen: 820) == 580)
        #expect(near(geometry.layoutWidth, 402))
    }

    @Test func anIPadsPanelGrowsIntoTheCardAndStaysOneToTheLargeHeight() {
        #expect(card.compactTop == 935)
        #expect(card.largeTop == 32)
        let compact = card.panel(top: card.compactTop)
        #expect(compact == CGRect(x: 120, y: 935, width: 580, height: 225))
        #expect(card.cornerRadius(top: card.compactTop) == 32 && card.bottomCornerRadius(top: card.compactTop) == 32)
        // At the large height: the same sides and bottom, the same corners, only taller.
        let large = card.panel(top: card.largeTop)
        #expect(large == CGRect(x: 120, y: 32, width: 580, height: 1128))
        #expect(card.cornerRadius(top: card.largeTop) == 32 && card.bottomCornerRadius(top: card.largeTop) == 32)
        let middle = (card.compactTop + card.largeTop) / 2
        #expect(card.panel(top: middle).minX == 120 && card.panel(top: middle).maxY == 1160)
        // Never scaled; laid out at the height drawn.
        #expect(card.contentScale(top: card.compactTop) == 1 && card.contentScale(top: card.largeTop) == 1)
        #expect(near(card.layoutHeight(top: middle), 1160 - middle))
        #expect(near(card.travel(top: card.largeTop), 1) && card.travel(top: card.compactTop) == 0)
        // At the capsule, the panel is the capsule.
        #expect(card.panel(top: card.capsule.minY) == card.capsule)
    }

    @Test func anIPadsSwipedCardClosesFromItsHeight() {
        // The large card let go a little down: the panel at the large top.
        let large = card.swipeStart(sheet: CGRect(x: 120, y: 60, width: 580, height: 1128))
        #expect(large.top == 32 && large.drop == 28)
        // The compact card swiped 100 points down.
        let compact = card.swipeStart(sheet: CGRect(x: 120, y: 1035, width: 580, height: 225))
        #expect(compact.top == 935 && compact.drop == 100)
    }

    @MainActor
    @Test func anIPadsCardIsLearnedWhateverItsSize() {
        let screen = CGSize(width: 820, height: 1179)
        let height = screen.height
        FloatingSheet.learned[height] = nil
        defer { FloatingSheet.learned[height] = nil }
        // Far from every guess: a wider card, higher up.
        let frame = CGRect(x: 60, y: 900, width: 700, height: 225)
        let outline = SheetOutline(frame: frame, scale: 1, cornerRadius: 30, bottomCornerRadius: 28)
        FloatingSheet.learn(
            frame: frame, outline: outline, screen: screen, guess: FloatingSheet.estimateCard(screen: screen),
            bottomSafeArea: 20)
        let learned = FloatingSheet.learned[height]
        #expect(learned?.cardWidth == 700 && learned?.bottom == 1125 && learned?.scale == 1)
        #expect(learned?.cornerRadius == 30 && learned?.bottomCornerRadius == 28)
    }

    @Test func thePanelIsAvailableOnAnIPhoneInPortraitAndAnIPadsRisingCard() {
        func available(
            _ idiom: UIUserInterfaceIdiom, _ width: UserInterfaceSizeClass?, _ height: UserInterfaceSizeClass?,
            window: UserInterfaceSizeClass?, rises: Bool = true
        ) -> Bool {
            PlayerPullGeometry.isAvailable(
                idiom: idiom, horizontalSizeClass: width, verticalSizeClass: height, windowWidth: window,
                sheetsRiseFromBottom: rises)
        }
        #expect(available(.phone, .compact, .regular, window: .compact))
        #expect(available(.phone, .compact, .regular, window: .compact, rises: false))
        // iPhone landscape: the sheet shows full height.
        #expect(!available(.phone, .compact, .compact, window: .compact))
        #expect(!available(.phone, .regular, .compact, window: .regular))
        // An iPad window at regular width from iPadOS 26, told by the window's width class
        // (a sheet's own says compact).
        #expect(available(.pad, .regular, .regular, window: .regular))
        #expect(available(.pad, .compact, .regular, window: .regular))
        // Before iPadOS 26 (a card in the middle of the screen), and at compact width.
        #expect(!available(.pad, .regular, .regular, window: .regular, rises: false))
        #expect(!available(.pad, .compact, .regular, window: .compact))
    }

    @MainActor
    @Test func aSheetLearnedWithoutItsGlassUsesItsOwnInset() {
        let screen: CGFloat = 1003
        FloatingSheet.learned[screen] = nil
        Self.learn(frame: CGRect(x: 9, y: 712.4, width: 384, height: 250), outline: nil, screenHeight: screen)
        #expect(FloatingSheet.learned[screen]?.glassBottom == 994)
        FloatingSheet.learned[screen] = nil
    }

    /// An iPhone's large sheet has no glass, so no shadow of it either; an iPad's card keeps it.
    @Test func thePanelsGlassGoesAsAnIPhonesSheetFillsTheScreen() {
        #expect(geometry.glassOpacity(top: geometry.compactTop) == 1)
        #expect(near(geometry.glassOpacity(top: geometry.largeTop), 0))
        #expect(card.glassOpacity(top: card.largeTop) == 1)
    }

    @Test func theLargeSheetsCornersReplaceTheFloatingOnesAtTheTop() {
        let sheet = FloatingSheet.estimate(screen: CGSize(width: 402, height: 874), displayCornerRadius: 62)
        var geometry = PlayerPullGeometry(
            capsule: CGRect(x: 100, y: 800, width: 200, height: 48), screen: CGSize(width: 402, height: 874),
            compactHeight: 224, largeHeight: 778, sheet: sheet, bottomInset: 34)
        #expect(near(geometry.cornerRadius(top: geometry.largeTop), 38))
        geometry.largeCornerRadius = 30
        #expect(near(geometry.cornerRadius(top: geometry.largeTop), 30))
    }

    @MainActor
    @Test func theSheetsOutlineTeachesItsCorners() {
        let screen: CGFloat = 1001
        FloatingSheet.learned[screen] = nil
        let outline = SheetOutline(
            frame: CGRect(x: 8, y: 745.4, width: 386, height: 247.6), scale: 386.0 / 402, cornerRadius: 38,
            bottomCornerRadius: 47)
        Self.learn(frame: CGRect(x: 8, y: 745.4, width: 386, height: 215), outline: outline, screenHeight: screen)
        let learned = FloatingSheet.learned[screen]
        #expect(learned.map { near($0.layoutBottomCornerRadius, 47) } == true)
        #expect(learned.map { near($0.cornerRadius, 38 * 386 / 402) } == true)
        #expect(learned?.glassBottom == 993)
        FloatingSheet.learned[screen] = nil
    }

    /// A device whose sheet is drawn unlike any guess teaches its own shape, each rest
    /// replacing the last; a frame that is no resting sheet's teaches nothing.
    @MainActor
    @Test func theSheetItselfDecidesWhatIsLearned() {
        let screen: CGFloat = 1000
        FloatingSheet.learned[screen] = nil
        defer { FloatingSheet.learned[screen] = nil }
        #expect(Self.learn(frame: CGRect(x: 8, y: 744.4, width: 386, height: 215), screenHeight: screen))
        #expect(FloatingSheet.learned[screen]?.bottom == 959.4)
        #expect(Self.learn(frame: CGRect(x: 16, y: 700, width: 370, height: 215), screenHeight: screen))
        #expect(FloatingSheet.learned[screen]?.bottom == 915)
        #expect(FloatingSheet.learned[screen].map { near($0.scale, 370.0 / 402) } == true)
        // Off the screen's bottom, off center, or as wide as the screen where sheets float.
        #expect(!Self.learn(frame: CGRect(x: 8, y: 900, width: 386, height: 215), screenHeight: screen))
        #expect(!Self.learn(frame: CGRect(x: 0, y: 700, width: 386, height: 215), screenHeight: screen))
        #expect(!Self.learn(frame: CGRect(x: 0, y: 700, width: 402, height: 215), screenHeight: screen))
        #expect(FloatingSheet.learned[screen]?.bottom == 915)
    }

    /// Bottom corners read as square over a home indicator are a read not answered yet.
    @MainActor
    @Test func unansweredBottomCornersKeepTheGuess() {
        let screen: CGFloat = 1002
        defer { FloatingSheet.learned[screen] = nil }
        let outline = SheetOutline(
            frame: CGRect(x: 8, y: 745.4, width: 386, height: 247.6), scale: 386.0 / 402, cornerRadius: 40, bottomCornerRadius: 0)
        Self.learn(frame: CGRect(x: 8, y: 745.4, width: 386, height: 215), outline: outline, screenHeight: screen)
        let learned = FloatingSheet.learned[screen]
        #expect(learned.map { near($0.layoutBottomCornerRadius, 54) } == true)
        #expect(learned.map { near($0.layoutCornerRadius, 40) } == true)
    }

    // MARK: The real sheet

    /// The panel meets a sheet drawn otherwise than its guess: it comes to rest exactly where
    /// the sheet is, going there steadily. One that looks the same moves nothing.
    @Test func thePanelMeetsASheetDrawnOtherwise() throws {
        let scale: CGFloat = 378.0 / 402
        let frame = CGRect(x: 12, y: 600, width: 378, height: 224 * scale)
        let outline = SheetOutline(
            frame: CGRect(x: 12, y: 600, width: 378, height: 262), scale: scale, cornerRadius: 44, bottomCornerRadius: 50)
        let real = try #require(geometry.meeting(frame: frame, outline: outline, at: .compact, floats: true))
        #expect(near(real.compactTop, 600))
        let panel = real.panel(top: real.compactTop)
        #expect(near(panel.minX, 12) && near(panel.width, 378) && near(panel.maxY, 862))
        #expect(near(real.cornerRadius(top: real.compactTop), 44 * scale))
        #expect(geometry.toward(real, share: 0) == geometry)
        #expect(geometry.toward(real, share: 1) == real)
        let half = geometry.toward(real, share: 0.5)
        let start = geometry.panel(top: geometry.compactTop).minX
        #expect(near(half.panel(top: half.compactTop).minX, (start + 12) / 2))
        // The same sheet once met.
        #expect(real.meeting(frame: frame, outline: outline, at: .compact, floats: true) == nil)
        // The frame of a passing layout, unlike the glass: nothing to go to.
        let passing = frame.offsetBy(dx: 0, dy: 30)
        #expect(geometry.meeting(frame: passing, outline: outline, at: .compact, floats: true) == nil)
    }

    @Test func thePanelMeetsTheLargeSheetsTopAndCorners() throws {
        let frame = CGRect(x: 0, y: 58, width: 402, height: 782)
        let outline = SheetOutline(
            frame: CGRect(x: 0, y: 58, width: 402, height: 816), scale: 1, cornerRadius: 30, bottomCornerRadius: 0)
        let real = try #require(geometry.meeting(frame: frame, outline: outline, at: .large, floats: true))
        #expect(near(real.largeTop, 58) && near(real.cornerRadius(top: real.largeTop), 30))
        #expect(real.sheet == geometry.sheet)
    }

    @MainActor
    @Test func aPullMeetsOnlyAtAHeight() {
        let pull = PlayerPull()
        var other = geometry
        other.compactHeight = 240
        pull.meet(other)
        #expect(pull.meeting == nil)
        pull.expand(geometry, to: .compact)
        pull.meet(other)
        #expect(pull.meeting == other && pull.met == 1 && pull.top == other.compactTop)
        pull.end()
        #expect(pull.meeting == nil && pull.met == 0)
    }

    // MARK: Before iOS 26

    /// An iPhone's sheet before iOS 26: as wide as the screen, opaque, square at the bottom.
    @MainActor
    @Test func aSheetAsWideAsTheScreen() {
        let screen = CGSize(width: 402, height: 1004)
        let guess = FloatingSheet.estimateFullWidth(screen: screen, bottomSafeArea: 34)
        #expect(guess.fillsWidth && guess.scale == 1 && guess.bottom == 970 && guess.glassBottom == 1004)
        defer { FloatingSheet.learned[screen.height] = nil }
        let outline = SheetOutline(
            frame: CGRect(x: 0, y: 746, width: 402, height: 258), scale: 1, cornerRadius: 12, bottomCornerRadius: 12)
        FloatingSheet.learn(
            frame: CGRect(x: 0, y: 746, width: 402, height: 224), outline: outline, screen: screen, guess: guess,
            bottomSafeArea: 34, floats: false)
        let learned = FloatingSheet.learned[screen.height]
        #expect(learned?.fillsWidth == true && learned?.bottom == 970 && learned?.cornerRadius == 12)
        #expect(learned?.bottomCornerRadius == 0)
        let pull = PlayerPullGeometry(
            capsule: CGRect(x: 148, y: 930, width: 106, height: 48), screen: screen, compactHeight: 224,
            largeHeight: 900, sheet: guess, bottomInset: 34)
        #expect(pull.panel(top: pull.compactTop) == CGRect(x: 0, y: 746, width: 402, height: 258))
        #expect(pull.backgroundOpacity(top: pull.compactTop) == 1 && pull.backgroundOpacity(top: 930) == 0)
        // From iOS 26 only the layout's travel covers the glass.
        #expect(geometry.backgroundOpacity(top: geometry.compactTop) == 0)
    }

    @MainActor
    @Test func aHandOffPastItsTimeIsEndedOnce() async {
        let pull = PlayerPull()
        var recovered = 0
        pull.expand(geometry, to: .compact)
        pull.limitHandOff(to: .milliseconds(20)) { recovered += 1 }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(recovered == 1)
        // A pull that ended in time, or gave way to the next, is left alone.
        pull.end()
        pull.expand(geometry, to: .compact)
        pull.limitHandOff(to: .milliseconds(20)) { recovered += 1 }
        pull.end()
        pull.expand(geometry, to: .large)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(recovered == 1)
    }

    /// A wait that is over (the book opened in time) recovers nothing.
    @MainActor
    @Test func aHandOffsLimitCanceledEndsNothing() async {
        let pull = PlayerPull()
        var recovered = 0
        pull.expand(geometry, to: .compact)
        let limit = pull.limitHandOff(to: .milliseconds(20)) { recovered += 1 }
        limit.cancel()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(recovered == 0)
        #expect(pull.isActive)
    }

    @Test func thePanelWidensFirstAsTheScrubbersTrackDoes() {
        let span = 800 - geometry.compactTop
        // A fifth of the way up: half widened; 40% up and on: wholly.
        #expect(near(geometry.widening(top: 800 - span * 0.2), 0.5))
        #expect(near(geometry.widening(top: 800 - span * 0.4), 1))
        #expect(near(geometry.progress(top: 800 - span * 0.5), 0.5))
    }

    @Test func theIconsFadeOutAsThePlayerFadesIn() {
        let span = 800 - geometry.compactTop
        #expect(geometry.iconOpacity(top: 800) == 1)
        #expect(geometry.contentOpacity(top: 800) == 0)
        #expect(geometry.iconOpacity(top: 800 - span * 0.26) == 0)
        #expect(near(geometry.contentOpacity(top: geometry.compactTop), 1))
        // The reader dims only past compact, as under the sheet.
        #expect(geometry.dim(top: geometry.compactTop) == 0)
        #expect(near(geometry.dim(top: geometry.largeTop), PlayerPullGeometry.largeDim))
    }

    @Test func thePlayersLayoutIsCompactUntilTheFingerPassesIt() {
        #expect(geometry.layoutHeight(top: 800) == 224)
        #expect(near(geometry.layoutHeight(top: geometry.compactTop), 224))
        // 96 points up, 17% of the way to large: the content's bottom and scale have gone that
        // share toward the large sheet's (840, 1), so the drawn 312.18 points are 322.87 laid out.
        #expect(abs(geometry.layoutHeight(top: geometry.compactTop - 96) - 322.87) < 0.05)
        #expect(near(geometry.layoutHeight(top: geometry.largeTop), 778))
    }

    @Test func aPullSettlesBackIntoTheCapsuleOrAtAHeight() {
        #expect(geometry.target(top: 800, velocity: 0) == .dismiss)
        #expect(geometry.target(top: geometry.compactTop, velocity: 0) == .compact)
        #expect(geometry.target(top: geometry.largeTop, velocity: 0) == .large)
        // Up then back down to the bar, still: back into the capsule.
        #expect(geometry.target(top: 780, velocity: 0) == .dismiss)
        #expect(geometry.top(for: .dismiss) == 800)
        #expect(geometry.top(for: .compact) == geometry.compactTop)
        #expect(geometry.top(for: .large) == geometry.largeTop)
    }

    @MainActor
    @Test func aPullFollowsTheFingerUntilItLetsGo() {
        let pull = PlayerPull()
        pull.begin(geometry, top: 790)
        #expect(pull.isActive && pull.isDragging)
        pull.move(to: 700)
        #expect(pull.top == 700)
        pull.move(to: 950)
        #expect(pull.top == 800)
        let release = pull.release(velocity: 0)
        #expect(release?.target == .dismiss && release?.top == 800)
        #expect(!pull.isDragging && pull.settling == .dismiss)
        // A move after the lift moves nothing.
        pull.move(to: 600)
        #expect(pull.top == 800)
        pull.end()
        #expect(!pull.isActive && pull.top == nil)
    }

    @MainActor
    @Test func aCanceledTouchNeverCloses() {
        let pull = PlayerPull()
        pull.begin(geometry, top: geometry.compactTop)
        pull.move(to: 800)
        let release = pull.release(velocity: 3000, closes: false)
        #expect(release?.target == .compact && release?.top == geometry.compactTop)
        #expect(pull.settling == .compact)
    }

    @MainActor
    @Test func aTapGrowsThePanelOutOfTheCapsule() {
        let pull = PlayerPull()
        pull.expand(geometry, to: .large)
        #expect(pull.isActive && !pull.isDragging)
        #expect(pull.top == geometry.capsule.minY && pull.settling == .large)
        // No finger: a move does nothing.
        pull.move(to: 500)
        #expect(pull.top == geometry.capsule.minY)
        pull.end()
        #expect(!pull.isActive)
    }

    @MainActor
    @Test func aCloseShrinksThePanelFromTheSheetIntoTheCapsule() {
        let pull = PlayerPull()
        pull.collapse(geometry, from: geometry.compactTop, drop: 40)
        #expect(pull.isActive && !pull.isDragging && pull.settling == .dismiss)
        #expect(pull.top == geometry.compactTop && pull.drop == 40)
        // No finger: a move does nothing.
        pull.move(to: 500)
        #expect(pull.top == geometry.compactTop)
        pull.end()
        #expect(!pull.isActive && pull.drop == 0)
        // A drop up is none.
        pull.collapse(geometry, from: geometry.largeTop, drop: -10)
        #expect(pull.drop == 0)
        // A pull or a tap's expansion has none.
        pull.end()
        pull.collapse(geometry, from: geometry.compactTop, drop: 40)
        pull.expand(geometry, to: .compact)
        #expect(pull.drop == 0)
    }

    @Test func aSwipedSheetIsItsHeightsPanelMovedDown() {
        // The compact sheet swiped 138 points down, as drawn (215 points high).
        let compact = geometry.swipeStart(sheet: CGRect(x: 8, y: geometry.compactTop + 138, width: 386, height: 215))
        #expect(compact.top == geometry.compactTop && near(compact.drop, 138))
        // The large sheet swiped down, as drawn (its layout stays large as it goes).
        let large = geometry.swipeStart(sheet: CGRect(x: 0, y: 300, width: 402, height: 812))
        #expect(large.top == geometry.largeTop && near(large.drop, 238))
        // Above its height's top (let go between the heights): the panel at its top.
        let between = geometry.swipeStart(sheet: CGRect(x: 0, y: 40, width: 402, height: 812))
        #expect(between.top == geometry.largeTop && between.drop == 0)
    }

    @Test func theDimmingUnderASwipedSheetIsTheSheetsThere() {
        // The reader's goes with the sheet's top: none below compact.
        #expect(geometry.dim(top: geometry.compactTop, drop: 100) == 0)
        #expect(near(geometry.dim(top: geometry.largeTop, drop: 100), geometry.dim(top: geometry.largeTop + 100)))
        // The system's, over the tab view, with the share of the sheet still on the screen.
        var overTabs = geometry
        overTabs.dimAtLarge = Self.tabViewDim
        overTabs.dimAtCompact = Self.tabViewDim
        let room = geometry.screen.height - geometry.compactTop
        #expect(near(overTabs.dim(top: geometry.compactTop, drop: room / 2), 0.24))
        #expect(overTabs.dim(top: geometry.compactTop, drop: room) == 0)
        #expect(near(overTabs.dim(top: geometry.compactTop, drop: 0), 0.48))
    }

    @Test func aLetGoSettlesWhereTheTravelAndSpeedPoint() {
        let compact: CGFloat = 224
        let large: CGFloat = 778
        // Still: below half the compact height it goes, else the nearer height.
        #expect(PlayerPull.target(height: 100, velocity: 0, compact: compact, large: large) == .dismiss)
        #expect(PlayerPull.target(height: 120, velocity: 0, compact: compact, large: large) == .compact)
        #expect(PlayerPull.target(height: 480, velocity: 0, compact: compact, large: large) == .compact)
        #expect(PlayerPull.target(height: 520, velocity: 0, compact: compact, large: large) == .large)
        // A flick carries it: up from the bar to compact, down from compact away.
        #expect(PlayerPull.target(height: 90, velocity: -1500, compact: compact, large: large) == .compact)
        #expect(PlayerPull.target(height: 224, velocity: 1200, compact: compact, large: large) == .dismiss)
        #expect(PlayerPull.target(height: 400, velocity: -1000, compact: compact, large: large) == .large)
        // No large height known: never large.
        #expect(PlayerPull.target(height: 700, velocity: -2000, compact: compact, large: nil) == .compact)
    }

    @Test func theLiftsSpeedComesFromTheLastTenthOfASecond() {
        var velocity = PullVelocity()
        velocity.add(y: 800, at: 10.00)
        velocity.add(y: 760, at: 10.05)
        velocity.add(y: 720, at: 10.10)
        // Moving up 40 points every 50 ms.
        #expect(abs(velocity.velocity(liftedAt: 700, time: 10.125) - (-800)) < 0.01)
        // A finger that stopped before lifting lets go still.
        #expect(velocity.velocity(liftedAt: 720, time: 10.8) == 0)
        // Old moves are dropped as new ones come.
        velocity.add(y: 700, at: 11.0)
        #expect(velocity.samples.count == 1)
    }
}
