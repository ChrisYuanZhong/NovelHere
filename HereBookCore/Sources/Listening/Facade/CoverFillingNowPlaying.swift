import BookLibrary
import Foundation
import ListeningCoordinator
import Synchronization

/// The app's `NowPlayingPublishing` with the book's stored cover filled in. The coordinator
/// publishes `NowPlayingInfo.coverImageURL` as nil: it reads books through `BookTextSource`,
/// which knows no files, and the cover is a file of the library (`BookLibrary.coverImageURL`).
/// A book without one is passed on with nil, and the iOS adapter draws its generated cover
/// (decision 117).
///
/// A cover found is looked up once per book (a listing of the book's directory), not at
/// every publication, and off the main actor: the coordinator publishes at every change of
/// state, chapter or speed. The URL found is kept while the same book is published and its
/// file is there (a re-import may store the cover under another name). Having none is not
/// kept: the listing is made again at each publication (off the main actor, a few
/// microseconds), so a book replaced, while it is published, by a file that has a cover
/// shows that cover at once, never its generated one.
///
/// Made by the facade at launch around `Environment.nowPlaying`; called by the coordinator.
struct CoverFillingNowPlaying: NowPlayingPublishing {
    let inner: any NowPlayingPublishing
    let library: BookLibrary
    private let cache = Cache()

    init(inner: any NowPlayingPublishing, library: BookLibrary) {
        self.inner = inner
        self.library = library
    }

    func publish(_ info: NowPlayingInfo) async {
        var info = info
        if info.coverImageURL == nil {
            info.coverImageURL = await cover(of: info.bookID)
        }
        await inner.publish(info)
    }

    func clear() async {
        await inner.clear()
    }

    @concurrent
    private func cover(of bookID: String) async -> URL? {
        if let known = cache.cover(of: bookID) { return known }
        let url = library.coverImageURL(bookID: bookID)
        if let url { cache.keep(url, for: bookID) }
        return url
    }

    /// The last book's cover file, while it is there.
    private final class Cache: Sendable {
        private let state = Mutex<(bookID: String, url: URL)?>(nil)

        func cover(of bookID: String) -> URL? {
            guard let known = state.withLock({ $0 }), known.bookID == bookID,
                FileManager.default.fileExists(atPath: known.url.path)
            else { return nil }
            return known.url
        }

        func keep(_ url: URL, for bookID: String) {
            state.withLock { $0 = (bookID, url) }
        }
    }
}
