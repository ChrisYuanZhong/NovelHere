import CoreGraphics
import Testing
import UIKit
@testable import NovelHere

/// The centered column of 书架, 听书 and 设置 on an iPad (the iPad check of PLAN M9): an iPhone
/// and narrow iPad windows keep the full width.
struct ReadableWidthTests {
    @Test func anIPhoneKeepsTheFullWidth() {
        #expect(ReadableWidth.padding(forWidth: 440, idiom: .phone) == 0)
        #expect(ReadableWidth.padding(forWidth: 956, idiom: .phone) == 0)
    }

    @Test func aWideIPadWindowKeepsTheRowsToTheReadersWidestColumn() {
        // 13-inch landscape and portrait: the rows, inside the list's own margin, are 680 wide.
        #expect(ReadableWidth.padding(forWidth: 1376, idiom: .pad) == 328)
        #expect(ReadableWidth.padding(forWidth: 1032, idiom: .pad) == 156)
        #expect(ReadableWidth.padding(forWidth: 1376, idiom: .pad) * 2 + 2 * ReadableWidth.listMargin + 680 == 1376)
    }

    @Test func aNarrowIPadWindowKeepsTheFullWidth() {
        #expect(ReadableWidth.padding(forWidth: 375, idiom: .pad) == 0)
        #expect(ReadableWidth.padding(forWidth: 680, idiom: .pad) == 0)
        #expect(ReadableWidth.padding(forWidth: 720, idiom: .pad) == 0)
        #expect(ReadableWidth.padding(forWidth: 722, idiom: .pad) == 1)
    }
}
