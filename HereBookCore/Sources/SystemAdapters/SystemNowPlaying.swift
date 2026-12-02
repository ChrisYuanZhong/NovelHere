#if os(iOS)
import ListeningCoordinator
import MediaPlayer
import UIKit

/// `MPNowPlayingInfoCenter` as `NowPlayingPublishing` (PLAN 6.9): the chapter, the sentence
/// (decision 75), the book, the book's cover, elapsed time, duration, rate and playback state, and while the
/// on-device voice speaks the app's label for it (`NowPlayingDictionary`). The cover is
/// read off the main actor, once per book, and kept, small, while that book is published.
/// A publication never waits for it (the coordinator awaits `publish` while it opens a
/// book): what is known is shown at once, and the cover is added once it is decoded.
@MainActor
public final class SystemNowPlaying: NowPlayingPublishing {
    /// The published book's cover: one decode per file, which every publication of the
    /// book shares.
    private struct Cover {
        let url: URL
        let decoding: Task<UIImage?, Never>
        /// The artwork once decoded; `.some(nil)` for a file that is not an image.
        var artwork: MPMediaItemArtwork??
    }

    private let center: MPNowPlayingInfoCenter
    private let onDeviceVoiceLabel: String?
    private var cover: Cover?
    /// Counts publications and clears: a cover decoded after a later one came is not added
    /// to an earlier one's values.
    private var generation: UInt64 = 0

    /// - Parameter onDeviceVoiceLabel: the app's localized words for the on-device voice.
    public init(onDeviceVoiceLabel: String? = nil) {
        center = .default()
        self.onDeviceVoiceLabel = onDeviceVoiceLabel
    }

    public func publish(_ info: NowPlayingInfo) async {
        generation &+= 1
        let mine = generation
        guard let url = info.coverImageURL else {
            cover = nil
            show(info, artwork: nil)
            return
        }
        if cover?.url != url {
            cover = Cover(url: url, decoding: Task { await Self.loadImage(url) })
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
            guard cover?.url == url else { return }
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
        var values = NowPlayingDictionary.make(info, onDeviceVoiceLabel: onDeviceVoiceLabel)
        if let artwork { values[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = values
        center.playbackState = NowPlayingDictionary.playbackState(info.state)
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
