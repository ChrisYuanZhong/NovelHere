#if os(iOS)
import AVFAudio
import Foundation
import ListeningCoordinator
import MediaPlayer
import Testing
import UIKit
@testable import SystemAdapters

/// The iOS adapters against the system's own objects (simulator runs only).
@MainActor @Suite(.serialized) struct SystemAdapterDeviceTests {
    /// What is published is what the lock screen gets, at once; the cover is loaded once per
    /// book, added when decoded and kept while the book is published; `clear` empties it.
    @Test func nowPlayingPublishesTheCoverOnceAndClears() async throws {
        let (cover, image) = try Self.coverFile()
        defer { try? FileManager.default.removeItem(at: cover) }
        var info = NowPlayingDictionaryTests.info
        info.coverImageURL = cover
        let nowPlaying = SystemNowPlaying()
        let center = MPNowPlayingInfoCenter.default()

        await nowPlaying.publish(info)
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == info.chapterTitle)
        #expect(center.playbackState == .playing)
        let first = try #require(await Self.artwork(of: center))
        #expect(first.bounds.size == image.size)
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == info.chapterTitle)
        info.elapsedSeconds = 20
        info.state = .paused
        await nowPlaying.publish(info)
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork === first)
        #expect(center.playbackState == .paused)

        await nowPlaying.clear()
        #expect(center.nowPlayingInfo == nil)
        #expect(center.playbackState == .stopped)
    }

    /// A cover decoded after the book was cleared shows nothing.
    @Test func aCoverDecodedAfterAClearIsNotShown() async throws {
        let (cover, _) = try Self.coverFile()
        defer { try? FileManager.default.removeItem(at: cover) }
        var info = NowPlayingDictionaryTests.info
        info.coverImageURL = cover
        let nowPlaying = SystemNowPlaying()
        let center = MPNowPlayingInfoCenter.default()

        await nowPlaying.publish(info)
        await nowPlaying.clear()
        #expect(await Self.artwork(of: center, waiting: .milliseconds(500)) == nil)
        #expect(center.nowPlayingInfo == nil)
    }

    /// A 40 x 60 gray PNG in the temporary directory.
    private static func coverFile() throws -> (URL, UIImage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-cover-\(UUID().uuidString).png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        try #require(image.pngData()).write(to: url)
        return (url, image)
    }

    /// The artwork shown, once it is there (nil after `waiting`).
    private static func artwork(of center: MPNowPlayingInfoCenter, waiting: Duration = .seconds(2)) async
        -> MPMediaItemArtwork?
    {
        let end = ContinuousClock.now + waiting
        while ContinuousClock.now < end {
            if let artwork = center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork { return artwork }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// PLAN 6.9: `.playback`, `.spokenAudio`; asking again while active changes nothing.
    @Test func theSessionIsActivatedForSpokenAudio() async throws {
        let session = SystemAudioSession()
        try await session.activate()
        try await session.activate()
        #expect(AVAudioSession.sharedInstance().category == .playback)
        #expect(AVAudioSession.sharedInstance().mode == .spokenAudio)
        await session.deactivate()
    }
}
#endif
