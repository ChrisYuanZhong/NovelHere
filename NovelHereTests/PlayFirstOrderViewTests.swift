import CoreModel
import Foundation
import Testing
@testable import NovelHere

/// Play First as a list (requests-6 decision 51): the pure rules `PlayFirstView` moves and
/// resets with.
struct PlayFirstOrderViewTests {
    @Test func aDragMovesASourceAndKeepsEveryOne() {
        let order = PlayFirstOrder.default
        // Downloads dragged to the top.
        #expect(order.moved(fromOffsets: IndexSet(integer: 2), toOffset: 0).sources == [.downloads, .current, .buffer])
        // Current dragged below the buffer.
        #expect(order.moved(fromOffsets: IndexSet(integer: 0), toOffset: 2).sources == [.buffer, .current, .downloads])
        // Dropped where it was: unchanged.
        #expect(order.moved(fromOffsets: IndexSet(integer: 1), toOffset: 1) == order)
        #expect(order.moved(fromOffsets: IndexSet(integer: 1), toOffset: 2) == order)
    }

    @Test func moveUpAndDownStopAtTheEnds() {
        let order = PlayFirstOrder.default
        #expect(!PlayFirstRows.canMove(.current, up: true, in: order))
        #expect(PlayFirstRows.canMove(.current, up: false, in: order))
        #expect(PlayFirstRows.canMove(.downloads, up: true, in: order))
        #expect(!PlayFirstRows.canMove(.downloads, up: false, in: order))
        #expect(order.moving(.buffer, up: true).sources == [.buffer, .current, .downloads])
        #expect(order.moving(.buffer, up: false).sources == [.current, .downloads, .buffer])
    }

    @Test func resetShowsOnlyForAnotherOrder() {
        #expect(!PlayFirstRows.offersReset(.default))
        #expect(PlayFirstRows.offersReset(PlayFirstOrder([.downloads, .current, .buffer])))
    }
}
