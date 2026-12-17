import Foundation
import Testing
@testable import NovelHere

struct AutoPageTurnTests {
    @Test func toolbarChoices() {
        typealias Choice = ReaderBarPreference.Controls
        #expect(!Choice.headphones.includes(.autoTurn))
        for (first, second) in [(Choice.headphones, Choice.autoTurn), (.autoTurn, .headphones)] {
            #expect(Choice.skipButtons.setting(first, enabled: true) == first)
            #expect(first.setting(second, enabled: true) == .both)
            #expect(Choice.both.includes(first))
            #expect(Choice.both.setting(second, enabled: false) == first)
            #expect(first.setting(first, enabled: false) == .neither)
            #expect(first.setting(.skipButtons, enabled: true) == .skipButtons)
        }
        #expect(Choice.both.setting(.skipButtons, enabled: true) == .skipButtons)
        #expect(Choice.skipButtons.setting(.skipButtons, enabled: false) == .neither)
    }

    @Test func firmTapsMatchTheVisibleControls() {
        func hits(headphones: Bool, rtl: Bool) -> [CapsuleHit] {
            let centers: [CGFloat] = headphones ? [-66, -22, 22, 66] : [-44, 0, 44]
            return centers.map {
                CapsuleHit.item(atX: $0, midX: 0, showsStop: true, showsHeadphones: headphones,
                                showsAutoTurn: true, itemWidth: 44, rightToLeft: rtl)
            }
        }
        #expect(hits(headphones: true, rtl: false) == [.playPause, .stop, .autoTurn, .nowPlaying])
        #expect(hits(headphones: true, rtl: true) == [.nowPlaying, .autoTurn, .stop, .playPause])
        #expect(hits(headphones: false, rtl: false) == [.playPause, .stop, .autoTurn])
    }

    @Test func speedChangesApplyWithoutCatchingUp() {
        var motion = AutoScrollMotion()
        motion.seconds = 10
        #expect(motion.distance(at: 0, height: 600, scale: 2) == 0)
        #expect(motion.distance(at: 0.05, height: 600, scale: 2) == 3)
        motion.seconds = 2
        #expect(motion.distance(at: 0.1, height: 600, scale: 2) == 15)
    }

    @Test(arguments: [30, 60, 120])
    func scrollsOneScreenInTheSelectedTime(fps: Int) {
        var motion = AutoScrollMotion()
        var total = 0.0
        for frame in 0...(30 * fps) {
            total += motion.distance(at: Double(frame) / Double(fps), height: 775, scale: 3)
        }
        #expect(abs(total - 775) < 0.34)
        motion.lastFrame = nil
        #expect(motion.distance(at: 600, height: 775, scale: 3) == 0)
        #expect(motion.distance(at: 700, height: 775, scale: 3) < 3)
    }
}
