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
    /// What is published is what the lock screen gets; the cover is loaded once per book and
    /// kept while it is published; `clear` empties it.
    @Test func nowPlayingPublishesTheCoverOnceAndClears() async throws {
        let cover = FileManager.default.temporaryDirectory.appendingPathComponent("hb-cover-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: cover) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 60))
        }
        try #require(image.pngData()).write(to: cover)
        var info = NowPlayingDictionaryTests.info
        info.coverImageURL = cover
        let nowPlaying = SystemNowPlaying()
        let center = MPNowPlayingInfoCenter.default()

        await nowPlaying.publish(info)
        let first = try #require(center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        #expect(first.bounds.size == image.size)
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == info.chapterTitle)
        #expect(center.playbackState == .playing)
        info.elapsedSeconds = 20
        info.state = .paused
        await nowPlaying.publish(info)
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork === first)
        #expect(center.playbackState == .paused)

        await nowPlaying.clear()
        #expect(center.nowPlayingInfo == nil)
        #expect(center.playbackState == .stopped)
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
