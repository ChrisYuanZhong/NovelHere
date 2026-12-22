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

    /// With the rule lifted (`ReaderBarPreference.limitsCombinations`), all three show at once:
    /// the skip buttons flank playback and Stop, Auto Page Turn and Now Playing trail them.
    @Test func firmTapsMatchAllThreeButtonsTogether() {
        let hits = [-110, -66, -22, 22, 66, 110].map {
            CapsuleHit.item(atX: CGFloat($0), midX: 0, showsStop: true, showsHeadphones: true,
                            showsSkipButtons: true, showsAutoTurn: true, itemWidth: 44, rightToLeft: false)
        }
        #expect(hits == [.back, .playPause, .stop, .forward, .autoTurn, .nowPlaying])
        // Stop's coming adds a sixth 44-point item to five on an iPhone 18 Pro Max's 440 points.
        #expect(CapsuleLayout.edgeShift(barWidth: 440, showsSkipButtons: true, showsAutoTurn: true)
            == (6 * 44 - 5 * CapsuleLayout.itemWidth(barWidth: 440, items: 5)) / 2)
    }

    // MARK: - Previous / Next Chapter's switch (decision 145)

    /// The narrowest bar that holds six buttons at 44 points and the chapter buttons, 12 points
    /// clear of them.
    private var roomForAll: CGFloat {
        6 * CapsuleLayout.minimumWidth + 2 * (ReaderBottomBar.circleSize + CapsuleLayout.gapToCircles)
    }

    @Test func chapterButtonsStayWhereEverythingFits() {
        var bar = ReaderBarButtons(options: [])
        for option in ReaderBarButtons.allOptions { bar.set(option, enabled: true, barWidth: roomForAll) }
        #expect(bar.options == ReaderBarButtons.allOptions)
        #expect(bar.showsChapterButtons(barWidth: roomForAll))
    }

    @Test(arguments: [[ReaderBarPreference.Controls.headphones, .autoTurn, .skipButtons],
                      [.skipButtons, .headphones, .autoTurn], [.autoTurn, .skipButtons, .headphones]])
    func theLastButtonAndTheChapterButtonsTurnEachOtherOff(order: [ReaderBarPreference.Controls]) {
        let narrow = roomForAll - 1
        var bar = ReaderBarButtons(options: [])
        for option in order.dropLast() { bar.set(option, enabled: true, barWidth: narrow) }
        #expect(bar.chapterButtons)
        bar.set(order[2], enabled: true, barWidth: narrow)
        #expect(!bar.chapterButtons)
        #expect(bar.options == order)
        bar.setChapterButtons(enabled: true, barWidth: narrow)
        #expect(bar.chapterButtons)
        #expect(bar.options == Array(order.dropLast()))
        // And again, the other way around.
        bar.set(order[2], enabled: true, barWidth: narrow)
        #expect(!bar.chapterButtons)
    }

    /// Once off they stay off until turned back on, as any switch.
    @Test func turningAButtonOffLeavesTheChapterButtonsOff() {
        var bar = ReaderBarButtons(options: [.headphones, .autoTurn])
        bar.set(.skipButtons, enabled: true, barWidth: roomForAll - 1)
        bar.set(.headphones, enabled: false, barWidth: roomForAll - 1)
        #expect(!bar.chapterButtons)
        #expect(bar.options == [.autoTurn, .skipButtons])
    }

    /// On a bar where five buttons don't fit either, as many go as it takes, the last first.
    @Test func chapterButtonsTurnOffAsManyAsTheyNeed() {
        let room = roomForAll - 2 * CapsuleLayout.minimumWidth
        var bar = ReaderBarButtons(options: [.headphones, .skipButtons, .autoTurn], chapterButtons: false)
        bar.setChapterButtons(enabled: true, barWidth: room)
        #expect(bar.options == [.headphones])
        #expect(bar.showsChapterButtons(barWidth: room))
    }

    /// A bar made narrower (the device turned) hides them and keeps the choice.
    @Test func aNarrowerBarHidesTheChapterButtonsWithoutTurningThemOff() {
        let bar = ReaderBarButtons(options: ReaderBarButtons.allOptions)
        #expect(!bar.showsChapterButtons(barWidth: roomForAll - 1))
        #expect(bar.showsChapterButtons(barWidth: 2 * roomForAll))
        // Not laid out yet.
        #expect(bar.showsChapterButtons(barWidth: 0))
    }

    /// Without them the capsule has their room, inside the bar's margin.
    @Test func theCapsuleTakesTheChapterButtonsRoom() {
        let bar = roomForAll - 1
        let width = CapsuleLayout.itemWidth(barWidth: bar, items: 6, showsChapterButtons: false)
        #expect(width > CapsuleLayout.itemWidth(barWidth: bar, items: 6))
        #expect(6 * width <= bar - 2 * ReaderBottomBar.sideMargin)
        #expect(CapsuleLayout.sideMargin(barWidth: bar, items: 6, showsChapterButtons: false) == ReaderBottomBar.sideMargin)
        #expect(CapsuleLayout.sideMargin(barWidth: roomForAll, items: 6, showsChapterButtons: true) == 0)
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
