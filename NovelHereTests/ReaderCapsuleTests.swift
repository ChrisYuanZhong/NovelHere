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
}
