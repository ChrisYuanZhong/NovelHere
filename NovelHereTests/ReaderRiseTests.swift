import QuartzCore
import Testing
import UIKit

@testable import NovelHere

/// The page that rises for the reader as the player leaves (`ReaderRise`): it covers the
/// window until the reader's text shows, and never stays longer than its limits.
@MainActor
struct ReaderRiseTests {
    private func rise(in window: UIWindow) -> ReaderRise {
        let rise = ReaderRise()
        rise.begin(in: window, picture: UIView(frame: CGRect(x: 0, y: 60, width: 390, height: 784)), shade: nil, page: .white)
        return rise
    }

    private func window() -> UIWindow {
        UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    }

    /// How long until `condition` holds, at most `limit` seconds.
    private func time(within limit: TimeInterval = 10, until condition: () -> Bool) async throws -> TimeInterval? {
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < limit {
            if condition() { return CACurrentMediaTime() - start }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// The player is on its way before the page follows, with no pause after it.
    @Test func thePageFollowsThePlayer() {
        #expect(ReaderRise.pause > ReaderRise.leaving / 2)
        #expect(ReaderRise.pause <= ReaderRise.leaving)
    }

    /// The text shows as soon as it is ready, on the page still rising; the stand-ins stay
    /// until the page has landed.
    @Test func theTextRidesThePage() async throws {
        let window = window()
        let rise = rise(in: window)
        #expect(rise.superview === window)
        rise.readerComing()
        rise.readerCame()
        rise.textShown()
        #expect(try await time { rise.isUncovering } != nil)
        #expect(rise.superview === window)
        let gone = try #require(try await time { rise.superview == nil })
        #expect(gone >= ReaderRise.landing - 0.3)
        #expect(window.subviews.isEmpty)
    }

    /// A reader whose text never comes (a book that can't be opened) is uncovered all the same.
    @Test func thePageLeavesAReaderWithNoText() async throws {
        let window = window()
        let rise = rise(in: window)
        rise.readerCame()
        #expect(try await time { rise.superview == nil } != nil)
    }

    /// A reader that never comes leaves no page over the app.
    @Test func thePageLeavesWithNoReader() async throws {
        let window = window()
        let rise = rise(in: window)
        let left = try #require(try await time { rise.superview == nil })
        #expect(left >= ReaderRise.readerLimit - 0.05)
    }
}
