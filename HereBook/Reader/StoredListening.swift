import Foundation

/// The paused sentence a reader keeps for its book while another book, or none, is open for
/// listening (`ListeningMark.shown`'s `stored`): read from storage when the reader opened, then
/// the last sentence the coordinator showed in this book. Any Stop of this book empties it, and
/// a read begun before the Stop is not applied (decision 68). Pure.
struct StoredListening: Equatable {
    private(set) var mark: ListeningMark?
    /// Raised at every change made by the coordinator's sentence or a Stop: a read of the
    /// stored position begun under an older one is not applied.
    private(set) var generation = 0

    /// The coordinator's sentence in this book, kept paused, only while this book is open
    /// for listening with a listening position (a stale snapshot without one keeps nothing).
    mutating func remember(_ mark: ListeningMark?, isOpenHere: Bool, hasPosition: Bool) {
        guard let mark, isOpenHere, hasPosition, self.mark != mark.paused else { return }
        self.mark = mark.paused
        generation &+= 1
    }

    /// The stored position's sentence read at open: applied only if nothing came since
    /// `generation` and none is kept.
    mutating func read(_ mark: ListeningMark, at generation: Int) {
        guard generation == self.generation, self.mark == nil else { return }
        self.mark = mark.paused
    }

    /// Any Stop of this book: nothing kept, and a read still under way is not applied.
    mutating func stopped() {
        mark = nil
        generation &+= 1
    }
}
