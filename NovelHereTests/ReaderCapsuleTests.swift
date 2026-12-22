import CoreGraphics
import Foundation
import Testing
@testable import NovelHere

/// The reader's capsule with Stop (decision 68): which item a firm tap after a hold lands on
/// (`CapsuleHit`), and the items' width on narrow bars (`CapsuleLayout`, C21).
struct ReaderCapsuleTests {
    @Test func skipButtonsSurroundPlayback() {
        func hits(stop: Bool, rtl: Bool = false) -> [CapsuleHit] {
            let centers: [CGFloat] = stop ? [-66, -22, 22, 66] : [-44, 0, 44]
            return centers.map {
                CapsuleHit.item(atX: $0, midX: 0, showsStop: stop, showsHeadphones: false,
                                showsSkipButtons: true, itemWidth: 44, rightToLeft: rtl)
            }
        }
        #expect(hits(stop: false) == [.back, .playPause, .forward])
        #expect(hits(stop: true) == [.back, .playPause, .stop, .forward])
        #expect(hits(stop: true, rtl: true) == [.forward, .stop, .playPause, .back])
    }

    @Test func hiddenHeadphonesLeaveOnlyPlaybackAndOptionalStop() {
        func hit(_ x: CGFloat, stop: Bool, rtl: Bool = false) -> CapsuleHit {
            CapsuleHit.item(atX: x, midX: 0, showsStop: stop, showsHeadphones: false, itemWidth: 50, rightToLeft: rtl)
        }
        #expect(hit(20, stop: false) == .playPause)
        #expect(hit(-20, stop: true) == .playPause)
        #expect(hit(20, stop: true) == .stop)
        #expect(hit(-20, stop: true, rtl: true) == .stop)
        let diameter = ReaderBottomBar.capsuleItem.height
        #expect(CapsuleLayout.itemWidth(barWidth: 0, items: 1) == diameter)
        #expect(CapsuleLayout.itemWidth(barWidth: 320, items: 1) == diameter)
        #expect(CapsuleLayout.edgeShift(barWidth: 320, showsHeadphones: false) == ReaderBottomBar.capsuleItem.width - diameter / 2)
    }

    @Test func tutorialEndsAfterTheThreeReaderActions() {
        let first = ReaderTutorialStep.first
        #expect(first == .navigate)
        #expect(first.next == .contents)
        #expect(first.next.next == .player)
        #expect(first.next.next.next == .finished)
        #expect(ReaderTutorialStep.finished.next == .finished)
    }

    @Test func twoItemsSplitAtTheMiddle() {
        func hit(_ x: CGFloat, rtl: Bool = false) -> CapsuleHit {
            CapsuleHit.item(atX: x, midX: 200, showsStop: false, itemWidth: 53, rightToLeft: rtl)
        }
        #expect(hit(180) == .playPause)
        #expect(hit(220) == .nowPlaying)
        #expect(hit(180, rtl: true) == .nowPlaying)
        #expect(hit(220, rtl: true) == .playPause)
    }

    @Test func threeItemsAreThirdsAndTheEdgesClamp() {
        func hit(_ x: CGFloat, rtl: Bool = false) -> CapsuleHit {
            CapsuleHit.item(atX: x, midX: 200, showsStop: true, itemWidth: 53, rightToLeft: rtl)
        }
        // The capsule runs 120.5 … 279.5.
        #expect(hit(140) == .playPause)
        #expect(hit(200) == .stop)
        #expect(hit(260) == .nowPlaying)
        #expect(hit(20) == .playPause)
        #expect(hit(390) == .nowPlaying)
        #expect(hit(140, rtl: true) == .nowPlaying)
        #expect(hit(200, rtl: true) == .stop)
        #expect(hit(260, rtl: true) == .playPause)
    }

    @Test func itemsNarrowOnlyOnNarrowBars() {
        #expect(CapsuleLayout.itemWidth(barWidth: 402, items: 3) == 53)
        #expect(CapsuleLayout.itemWidth(barWidth: 375, items: 3) == 53)
        #expect(CapsuleLayout.itemWidth(barWidth: 320, items: 3) == 48)
        #expect(CapsuleLayout.itemWidth(barWidth: 320, items: 2) == 53)
        #expect(CapsuleLayout.itemWidth(barWidth: 200, items: 3) == 44)
        // With VoiceOver, Position in Chapter's room comes off the items' (375: 199 points, 156 past a 43-point label).
        #expect(CapsuleLayout.itemWidth(barWidth: 375, items: 2, extra: 43) == 53)
        #expect(CapsuleLayout.itemWidth(barWidth: 375, items: 3, extra: 43) == 52)
    }

    /// Each end of the capsule moves by half the width Stop adds: Stop's transition holds it
    /// in its own place by as much, so it never slides across Now Playing.
    @Test func theCapsulesEndsMoveByHalfWhatStopAdds() {
        #expect(CapsuleLayout.edgeShift(barWidth: 402) == 26.5)
        #expect(CapsuleLayout.edgeShift(barWidth: 375) == 26.5)
        // 320 points: 2 × 53 becomes 3 × 48.
        #expect(CapsuleLayout.edgeShift(barWidth: 320) == 19)
    }

    /// As far from the screen's bottom as from its sides, inside a shallower safe area, and
    /// never at the very edge.
    @Test func theBarStandsInTheBottomSafeArea() {
        #expect(ReaderBottomBar.bottomPadding(safeArea: 34) == ReaderBottomBar.sideMargin)
        #expect(ReaderBottomBar.bottomPadding(safeArea: 20) == 20)
        #expect(ReaderBottomBar.bottomPadding(safeArea: 0) == PageGeometry.minimumBottomPadding)
    }
}

/// The room between the top bar's side buttons (`TopBarTitleRoom`).
struct TopBarTitleRoomTests {
    private typealias Span = TopBarTitleRoom.Span

    private func room(
        screen: CGFloat = 402, usable: Span = Span(minX: 0, maxX: 402), close: Span?, bookmark: Span?, appearance: Span?
    ) -> CGFloat? {
        TopBarTitleRoom(screenWidth: screen, usable: usable, close: close, bookmark: bookmark, appearance: appearance).width
    }

    @Test func isBetweenTheSideButtonsInEitherDirection() {
        #expect(room(close: Span(minX: 16, maxX: 60), bookmark: Span(minX: 281, maxX: 333),
                     appearance: Span(minX: 333, maxX: 386)) == 189)
        #expect(room(close: Span(minX: 342, maxX: 386), bookmark: Span(minX: 69, maxX: 121),
                     appearance: Span(minX: 16, maxX: 69)) == 189)
    }

    /// Frames 10 points inside the glass on every side leave the same room.
    @Test func allowsForGlassAroundSmallerFrames() {
        #expect(room(close: Span(minX: 26, maxX: 50), bookmark: Span(minX: 291, maxX: 323),
                     appearance: Span(minX: 343, maxX: 376)) == 189)
    }

    @Test func leavesTheSideSafeAreasOut() {
        #expect(room(screen: 874, usable: Span(minX: 62, maxX: 812), close: Span(minX: 78, maxX: 122),
                     bookmark: Span(minX: 691, maxX: 743), appearance: Span(minX: 743, maxX: 796)) == 537)
    }

    @Test func isUnknownUntilTheButtonsArePlacedOnThisScreen() {
        let close = Span(minX: 16, maxX: 60)
        let bookmark = Span(minX: 281, maxX: 333)
        #expect(room(close: close, bookmark: bookmark, appearance: nil) == nil)
        #expect(room(close: nil, bookmark: bookmark, appearance: Span(minX: 333, maxX: 386)) == nil)
        // The buttons where they were before the screen turned to portrait.
        #expect(room(close: close, bookmark: Span(minX: 691, maxX: 743), appearance: Span(minX: 743, maxX: 796)) == nil)
        // Not placed yet: on top of one another.
        #expect(room(close: Span(minX: 0, maxX: 44), bookmark: Span(minX: 0, maxX: 44),
                     appearance: Span(minX: 0, maxX: 44)) == nil)
    }
}
