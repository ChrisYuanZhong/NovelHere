import BookLibrary
import Foundation
import ListeningCoordinator

/// The app's `NowPlayingPublishing` with the book's stored cover filled in. The coordinator
/// publishes `NowPlayingInfo.coverImageURL` as nil: it reads books through `BookTextSource`,
/// which knows no files, and the cover is a file of the library (`BookLibrary.coverImageURL`).
///
/// Made by the facade at launch around `Environment.nowPlaying`; called by the coordinator.
struct CoverFillingNowPlaying: NowPlayingPublishing {
    let inner: any NowPlayingPublishing
    let library: BookLibrary

    func publish(_ info: NowPlayingInfo) async {
        var info = info
        if info.coverImageURL == nil {
            info.coverImageURL = library.coverImageURL(bookID: info.bookID)
        }
        await inner.publish(info)
    }

    func clear() async {
        await inner.clear()
    }
}
