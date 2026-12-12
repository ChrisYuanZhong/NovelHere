#if os(iOS)
import ListeningCoordinator
import MediaPlayer
import UIKit

/// `MPNowPlayingInfoCenter` as `NowPlayingPublishing` (PLAN 6.9): the chapter, the sentence
/// (decision 75), the book, the book's cover, elapsed time, duration, rate and playback
/// state (`NowPlayingDictionary`). The cover is
/// read off the main actor, once per book, and kept, small, while that book is published;
/// for a book without one, or with one that can't be read, the app's generated cover is
/// drawn instead (decision 117), the same way, as the app and Shortcuts show it. A publication never waits for it (the coordinator awaits `publish` while it
/// opens a book): what is known is shown at once, and the cover is added once it is decoded.
@MainActor
public final class SystemNowPlaying: NowPlayingPublishing {
    /// Draws the artwork of a book without a cover file from its title and author: the
    /// app's generated cover, which NovelHereCore does not draw. Called off the main actor.
    public typealias CoverDrawing = @Sendable (_ title: String, _ author: String?) -> CGImage?

    /// Where the artwork comes from: the book's cover file (its title and author, when the
    /// file can't be read), or its title and author.
    enum CoverSource: Equatable {
        case file(URL, title: String, author: String?)
        case drawn(title: String, author: String?)
    }

    /// The published book's cover: one decode (or drawing) per source, which every
    /// publication of the book shares.
    private struct Cover {
        let source: CoverSource
        let decoding: Task<UIImage?, Never>
        /// The artwork once decoded; `.some(nil)` for none (a file that is not an image,
        /// with no drawing to stand in for it).
        var artwork: MPMediaItemArtwork??
    }

    private let center: MPNowPlayingInfoCenter
    private let drawCover: CoverDrawing?
    private var cover: Cover?
    /// Counts publications and clears: a cover decoded after a later one came is not added
    /// to an earlier one's values.
    private var generation: UInt64 = 0

    /// - Parameter drawCover: the artwork of a book without a cover file; with none, such a
    ///   book is published without artwork.
    public init(drawCover: CoverDrawing? = nil) {
        center = .default()
        self.drawCover = drawCover
    }

    /// The artwork's source for a publication: its cover file, else (when the app draws
    /// covers) its title and author.
    static func coverSource(of info: NowPlayingInfo, drawsCovers: Bool) -> CoverSource? {
        if let url = info.coverImageURL { return .file(url, title: info.bookTitle, author: info.author) }
        return drawsCovers ? .drawn(title: info.bookTitle, author: info.author) : nil
    }

    public func publish(_ info: NowPlayingInfo) async {
        generation &+= 1
        let mine = generation
        guard let source = Self.coverSource(of: info, drawsCovers: drawCover != nil) else {
            cover = nil
            show(info, artwork: nil)
            return
        }
        if cover?.source != source {
            let drawCover = drawCover
            cover = Cover(source: source, decoding: Task { await Self.loadImage(source, drawing: drawCover) })
        }
        guard let current = cover else { return }
        if let known = current.artwork {
            show(info, artwork: known)
            return
        }
        show(info, artwork: nil)
        let shownAt = ContinuousClock.now
        Task {
            let image = await current.decoding.value
            guard cover?.source == source else { return }
            let artwork = cover?.artwork ?? image.map(Self.artwork)
            cover?.artwork = .some(artwork)
            guard let artwork, mine == generation else { return }
            // The system runs the elapsed time on from when it was set: set again as it was,
            // it would go back by the time the decode took.
            var shown = info
            let waited = ContinuousClock.now - shownAt
            shown.elapsedSeconds += (Double(waited.components.seconds) + Double(waited.components.attoseconds) / 1e18)
                * max(info.rate, 0)
            show(shown, artwork: artwork)
        }
    }

    public func clear() async {
        generation &+= 1
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        cover = nil
    }

    private func show(_ info: NowPlayingInfo, artwork: MPMediaItemArtwork?) {
        var values = NowPlayingDictionary.make(info)
        if let artwork { values[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = values
        center.playbackState = NowPlayingDictionary.playbackState(info.state)
    }

    /// The cover file read and decoded off the main actor, at the lock screen's size
    /// (`CoverThumbnail`): only that small bitmap is kept. A drawn cover is drawn there too,
    /// also for a file that can't be read (cut short, not an image the system reads).
    @concurrent
    private nonisolated static func loadImage(_ source: CoverSource, drawing: CoverDrawing?) async -> UIImage? {
        let title: String, author: String?
        switch source {
        case .file(let url, let bookTitle, let bookAuthor):
            if let data = try? Data(contentsOf: url), let image = CoverThumbnail.image(from: data) {
                return UIImage(cgImage: image)
            }
            (title, author) = (bookTitle, bookAuthor)
        case .drawn(let bookTitle, let bookAuthor):
            (title, author) = (bookTitle, bookAuthor)
        }
        return drawing?(title, author).map { UIImage(cgImage: $0) }
    }

    /// Nonisolated, so the request handler is too: MediaPlayer calls it on a queue of its own.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
#endif
