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

    /// How long until `rise` leaves the window, at most `limit` seconds.
    private func leaves(_ rise: ReaderRise, within limit: TimeInterval) async throws -> TimeInterval? {
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < limit {
            if rise.isLeaving { return CACurrentMediaTime() - start }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// Text ready before the page has landed: the page lands first.
    @Test func thePageLandsBeforeItLeaves() async throws {
        let window = window()
        let rise = rise(in: window)
        #expect(rise.superview === window)
        rise.readerCame()
        rise.textShown()
        let time = try #require(try await leaves(rise, within: 5))
        #expect(time >= ReaderRise.duration - 0.05)
    }

    /// A reader whose text never comes (a book that can't be opened) is uncovered all the same.
    @Test func thePageLeavesAReaderWithNoText() async throws {
        let window = window()
        let rise = rise(in: window)
        rise.readerCame()
        #expect(try await leaves(rise, within: 5) != nil)
    }

    /// A reader that never comes leaves no page over the app.
    @Test func thePageLeavesWithNoReader() async throws {
        let window = window()
        let rise = rise(in: window)
        let time = try #require(try await leaves(rise, within: 10))
        #expect(time >= ReaderRise.readerLimit - 0.05)
    }

    /// Another book's reader keeps its text until the page covers it.
    @Test func aReplacedBookWaitsForThePage() async {
        let window = window()
        let rise = rise(in: window)
        let start = CACurrentMediaTime()
        await rise.covers()
        #expect(CACurrentMediaTime() - start >= 0.2)
        #expect(!rise.isLeaving)
    }
}
