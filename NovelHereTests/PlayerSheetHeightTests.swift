import CoreGraphics
import SwiftUI
import Testing
@testable import NovelHere

/// The full player's two heights (requests-10 decision 65): the compact detent fits the
/// measured column under the measured top bar, stops at 55% of the screen, ignores
/// SwiftUI's narrow first pass, and its selection follows the height.
struct PlayerSheetHeightTests {
    /// The estimate is the column measured on the iPhone 18 Pro simulator at the default
    /// text size (three-button transport, no chapter buttons): 154 under the 70-point bar.
    @Test func theCompactDetentFitsTheColumnUnderTheBar() {
        #expect(PlayerSheetHeight.compact(column: 154, bar: 70, screenHeight: 874) == 224)
        #expect(PlayerSheetHeight.compact(column: 154.3, bar: 70, screenHeight: 874) == 225)
        #expect(PlayerSheetHeight.compact(
            column: PlayerSheetHeight.estimatedColumn, bar: PlayerSheetHeight.estimatedBar, screenHeight: 874) == 224)
        // At AX5 the column measured 388.3: under the cap.
        #expect(PlayerSheetHeight.compact(column: 388.3, bar: 70, screenHeight: 874) == 459)
    }

    @Test func theBarIsAsLaidOutUntilMeasuredAtThatTextSize() {
        #expect(PlayerSheetHeight.bar(measured: [.large: 66], laidOut: 74, at: .large) == 66)
        #expect(PlayerSheetHeight.bar(measured: [.large: 66], laidOut: 74, at: .accessibility5) == 74)
        // Nothing live yet.
        #expect(PlayerSheetHeight.bar(measured: [:], laidOut: nil, at: .large) == PlayerSheetHeight.estimatedBar)
    }

    /// Read at rest at a 224-point detent (laid out 224.06, its container 154.06): on the
    /// pixel grid, so a reading a hair off it never rounds the next detent up a point, and a
    /// real pixel more does.
    @Test func aRestingCompactLayoutGivesTheBarOnThePixelGrid() throws {
        #expect(PlayerSheetHeight.measuredBar(container: 154.06, compactHeight: 224, displayScale: 3) == 70)
        #expect(PlayerSheetHeight.measuredBar(container: 154, compactHeight: 224, displayScale: 3) == 70)
        let noisy = try #require(PlayerSheetHeight.measuredBar(container: 153.9999999, compactHeight: 224, displayScale: 3))
        #expect(PlayerSheetHeight.compact(column: 154, bar: noisy, screenHeight: 874) == 224)
        let third = try #require(PlayerSheetHeight.measuredBar(container: 154 - 1.0 / 3, compactHeight: 224, displayScale: 3))
        #expect(PlayerSheetHeight.compact(column: 154, bar: third, screenHeight: 874) == 225)
        #expect(PlayerSheetHeight.measuredBar(container: 154.2, compactHeight: 224, displayScale: 2) == 70)
        // Under a detent made with an estimate 10 points short (seen on the simulator).
        #expect(PlayerSheetHeight.measuredBar(container: 144, compactHeight: 214, displayScale: 3) == 70)
    }

    /// A container with no height (the sheet's first pass) or one that takes the whole
    /// sheet or more gives no bar, nor does a display scale not known.
    @Test func onlyAContainerUnderTheBarGivesIt() {
        #expect(PlayerSheetHeight.measuredBar(container: 0, compactHeight: 224, displayScale: 3) == nil)
        #expect(PlayerSheetHeight.measuredBar(container: 224, compactHeight: 224, displayScale: 3) == nil)
        #expect(PlayerSheetHeight.measuredBar(container: 230, compactHeight: 224, displayScale: 3) == nil)
        #expect(PlayerSheetHeight.measuredBar(container: 154, compactHeight: 224, displayScale: 0) == nil)
    }

    /// A card in the middle of the screen fits its bar and the whole column, as measured on
    /// iPadOS 18.6: the 640-point form sheet's 56-point bar over a 696.5-point column asks
    /// for 753, and the card at 753, or clamped to 730 in landscape, asks for the same.
    @Test func aCenteredCardFitsItsBarAndTheWholeColumn() {
        #expect(PlayerSheetHeight.cardHeight(sheet: 640, container: 584, column: 696.5) == 753)
        #expect(PlayerSheetHeight.cardHeight(sheet: 753, container: 697, column: 696.5) == 753)
        #expect(PlayerSheetHeight.cardHeight(sheet: 730, container: 674, column: 696.5) == 753)
    }

    /// The card's first layout, at the window's size before it is presented, gives the
    /// container the whole height: no bar, no fit; nor with no container or column yet.
    @Test func aLayoutWithNoBarFitsNoCard() {
        #expect(PlayerSheetHeight.cardHeight(sheet: 1180, container: 1180, column: 696.5) == nil)
        #expect(PlayerSheetHeight.cardHeight(sheet: 640, container: 0, column: 696.5) == nil)
        #expect(PlayerSheetHeight.cardHeight(sheet: 640, container: 584, column: 0) == nil)
    }

    @Test func theDetentAndThePanelTakeTheRememberedBar() {
        let saved = PlayerSheetHeight.rememberedBar
        defer { PlayerSheetHeight.rememberedBar = saved }
        PlayerSheetHeight.rememberedBar = [.xxxLarge: 66]
        #expect(PlayerSheetHeight.currentCompact(column: 154, dynamicTypeSize: .xxxLarge, screenHeight: 874) == 220)
    }

    @Test func theCompactDetentStopsAtFiftyFivePercent() {
        #expect(PlayerSheetHeight.compact(column: 600, bar: 70, screenHeight: 874) == 480)
        #expect(PlayerSheetHeight.compact(column: 410, bar: 70, screenHeight: 874) == 480)
        #expect(PlayerSheetHeight.compact(column: 409, bar: 70, screenHeight: 874) == 479)
        // Not known yet: uncapped.
        #expect(PlayerSheetHeight.compact(column: 600, bar: 70, screenHeight: 0) == 670)
    }

    @Test func aNarrowFirstPassIsNotAMeasurement() {
        #expect(!PlayerSheetHeight.accepts(width: 0))
        #expect(!PlayerSheetHeight.accepts(width: 48))
        #expect(!PlayerSheetHeight.accepts(width: 199.5))
        #expect(PlayerSheetHeight.accepts(width: 320))
        #expect(PlayerSheetHeight.accepts(width: 402))
    }

    @Test func theSelectionFollowsTheHeight() {
        #expect(PlayerDetent.compact.presentationDetent(compactHeight: 225) == .height(225))
        #expect(PlayerDetent.compact.presentationDetent(compactHeight: 480) == .height(480))
        #expect(PlayerDetent.large.presentationDetent(compactHeight: 225) == PlayerDetent.largeHeight)
        #expect(PlayerDetent(PlayerDetent.largeHeight) == .large)
        if #available(iOS 26, *) { #expect(PlayerDetent.largeHeight == .large) }
        #expect(PlayerDetent(.height(300)) == .compact)
        #expect(PlayerDetent(.height(225)) == .compact)
        #expect(PlayerDetent(.medium) == .compact)
        #expect(PlayerDetent(.large) == .large)
    }
}

/// The compact player's progress row (requests-10 decision 65): the play state's word goes
/// before the times in VoiceOver's value.
struct PlayerChapterProgressTests {
    @Test func noWordReadsTheTimesAlone() {
        let elapsed = PlayerFormat.spokenDuration(75)
        #expect(PlayerChapterProgress.accessibilityValueText(word: nil, elapsed: 75, duration: nil) == elapsed)
        #expect(PlayerChapterProgress.accessibilityValueText(word: "", elapsed: 75, duration: nil) == elapsed)
        let times = PlayerChapterProgress.accessibilityValueText(word: nil, elapsed: 1442, duration: 1456)
        #expect(times.contains(PlayerFormat.spokenDuration(1442)))
        #expect(times.contains(PlayerFormat.spokenDuration(1456)))
        // The value of the key, not the key itself.
        #expect(!times.contains("Spoken Time"))
    }

    /// In words, never as a clock: minutes go on past an hour, as in the figures shown.
    @Test func timesAreSpokenInWords() {
        let english = Locale(identifier: "en_US")
        #expect(PlayerFormat.spokenDuration(1442.9, locale: english) == "24 minutes, 2 seconds")
        #expect(PlayerFormat.spokenDuration(4503, locale: english) == "75 minutes, 3 seconds")
        #expect(PlayerFormat.spokenDuration(0, locale: english) == "0 seconds")
    }

    @Test func theWordComesFirst() {
        let times = PlayerChapterProgress.accessibilityValueText(word: nil, elapsed: 1442, duration: 1456)
        #expect(PlayerChapterProgress.accessibilityValueText(word: "Loading", elapsed: 1442, duration: 1456)
            == "Loading · " + times)
        #expect(PlayerChapterProgress.accessibilityValueText(word: "Finished", elapsed: 75, duration: nil)
            == "Finished · " + PlayerFormat.spokenDuration(75))
    }
}

/// The player over the reader (requests-10 addendum A5): nonmodal at compact, one sheet at a
/// time, and 回到朗读位置 just above the compact sheet.
struct PlayerOverReaderTests {
    /// The compact layout, and the reader told compact, only at the compact height with no
    /// page pushed (the voice page offers only the large height, modal: rotated from
    /// landscape to portrait with it pushed, the reader must not be told compact) and not in
    /// iPhone landscape.
    @Test func aPushedPageOrLandscapeIsNeverCompact() {
        #expect(PlayerDetent.showsCompactLayout(at: .compact, hasPushedPage: false, isLandscapePhone: false))
        #expect(!PlayerDetent.showsCompactLayout(at: .compact, hasPushedPage: true, isLandscapePhone: false))
        #expect(!PlayerDetent.showsCompactLayout(at: .compact, hasPushedPage: false, isLandscapePhone: true))
        #expect(!PlayerDetent.showsCompactLayout(at: .large, hasPushedPage: false, isLandscapePhone: false))
    }

    @Test func theReaderIsUsableOnlyUnderTheCompactPlayer() {
        #expect(PlayerOverReader.isReaderUsable(under: .compact))
        #expect(!PlayerOverReader.isReaderUsable(under: .large))
        #expect(!PlayerOverReader.isReaderUsable(under: nil))
    }

    /// The compact sheet's top at 618.3 (h 224 on an 874-point screen, measured): the band's
    /// bottom sits 270.7 points over the screen's bottom, so the capsule (5 points past its
    /// band) ends 10 points above the sheet. The bars' footer line (89 points up: 28, the
    /// 48-point bar and 13) is below it.
    @Test func theReturnButtonSitsJustAboveTheSheet() {
        let bottom = PlayerOverReader.returnButtonBottom(sheetTop: 618.3, screenHeight: 874, footerBottom: 89)
        #expect(abs(bottom - 270.7) < 0.01)
        let capsuleBottom = 874 - bottom + PlayerOverReader.returnButtonOverhang
        #expect(abs(capsuleBottom - (618.3 - PlayerOverReader.returnButtonGap)) < 0.01)
        // At the 55% cap (sheet top ≈ 392.6 at AX5) it rides higher with the sheet.
        #expect(abs(PlayerOverReader.returnButtonBottom(sheetTop: 392.6, screenHeight: 874, footerBottom: 89) - 496.4) < 0.01)
    }

    /// With no sheet, or before the screen is measured, the button keeps its own line; a sheet
    /// sliding away below that line (its reports go down to 876, off the screen) never takes
    /// the button down onto the bottom bar or the home indicator.
    @Test func theReturnButtonKeepsItsLineWithoutASheetAbove() {
        #expect(PlayerOverReader.returnButtonBottom(sheetTop: nil, screenHeight: 874, footerBottom: 89) == 89)
        #expect(PlayerOverReader.returnButtonBottom(sheetTop: 618.3, screenHeight: 0, footerBottom: 89) == 89)
        #expect(PlayerOverReader.returnButtonBottom(sheetTop: 876.3, screenHeight: 874, footerBottom: 89) == 89)
        #expect(PlayerOverReader.returnButtonBottom(sheetTop: 820, screenHeight: 874, footerBottom: 89) == 89)
        // The bars hidden: the page's footer line, 34 points up, is lower still.
        #expect(PlayerOverReader.returnButtonBottom(sheetTop: 820, screenHeight: 874, footerBottom: 34) == 69)
    }

    /// The compact sheet's reported frame (h 224) gives its top; the frame a sheet reports
    /// once it has left the window, and no frame, give none.
    @Test func theSheetTopIsABottomSheets() {
        #expect(PlayerOverReader.sheetTop(of: CGRect(x: 8, y: 618.27, width: 386, height: 215.08), screenHeight: 874) == 618)
        #expect(PlayerOverReader.sheetTop(of: CGRect(x: 16, y: 876.3, width: 386, height: 215.1), screenHeight: 874) == 876)
        #expect(PlayerOverReader.sheetTop(of: CGRect(x: 0, y: 0, width: 402, height: 224), screenHeight: 874) == nil)
        #expect(PlayerOverReader.sheetTop(of: nil, screenHeight: 874) == nil)
    }

    @Test func aPresentationWaitsForThePlayerToGo() {
        #expect(PlayerOverReader.route(isPlayerPresented: false, isPlayerShowing: false) == .presentNow)
        #expect(PlayerOverReader.route(isPlayerPresented: true, isPlayerShowing: true) == .closePlayerFirst)
        #expect(PlayerOverReader.route(isPlayerPresented: true, isPlayerShowing: false) == .afterPlayer)
    }
}
