#if os(iOS)
import ListeningCoordinator
import MediaPlayer
import UIKit

/// `MPNowPlayingInfoCenter` as `NowPlayingPublishing` (PLAN 6.9): title, chapter, author,
/// the book's cover, elapsed time, duration, rate and playback state, and while the
/// on-device voice speaks the app's label for it (`NowPlayingDictionary`). The cover is
/// read off the main actor, once per book, and kept, small, while that book is published.
@MainActor
public final class SystemNowPlaying: NowPlayingPublishing {
    private let center: MPNowPlayingInfoCenter
    private let onDeviceVoiceLabel: String?
    private var cover: (url: URL, artwork: MPMediaItemArtwork?)?
    /// Counts publications and clears: one that waited for its cover while a later one
    /// came does not overwrite it.
    private var generation: UInt64 = 0

    /// - Parameter onDeviceVoiceLabel: the app's localised words for the on-device voice.
    public init(onDeviceVoiceLabel: String? = nil) {
        center = .default()
        self.onDeviceVoiceLabel = onDeviceVoiceLabel
    }

    public func publish(_ info: NowPlayingInfo) async {
        generation &+= 1
        let mine = generation
        var values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: onDeviceVoiceLabel)
        let artwork = await artwork(for: info.coverImageURL)
        guard mine == generation else { return }
        if let artwork { values[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = values
        center.playbackState = NowPlayingDictionary.playbackState(info.state)
    }

    public func clear() async {
        generation &+= 1
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        cover = nil
    }

    private func artwork(for url: URL?) async -> MPMediaItemArtwork? {
        guard let url else {
            cover = nil
            return nil
        }
        if let cover, cover.url == url { return cover.artwork }
        let artwork = await Self.loadImage(url).map(Self.artwork)
        cover = (url, artwork)
        return artwork
    }

    /// The cover file read and decoded off the main actor, at the lock screen's size
    /// (`CoverThumbnail`): only that small bitmap is kept.
    @concurrent
    private nonisolated static func loadImage(_ url: URL) async -> UIImage? {
        guard let data = try? Data(contentsOf: url), let image = CoverThumbnail.image(from: data) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Nonisolated, so the request handler is too: MediaPlayer calls it on a queue of its own.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
#endif
