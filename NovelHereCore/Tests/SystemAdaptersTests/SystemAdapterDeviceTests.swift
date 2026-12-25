#if os(iOS)
import AVFAudio
import Foundation
import ListeningCoordinator
import ListeningContracts
import MediaPlayer
import Synchronization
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

    /// Decision 117: a book without a cover file gets the app's drawn cover, drawn once
    /// from its title and author while the book is published; a cover file wins over it;
    /// with no drawing given, such a book has no artwork.
    @Test func aBookWithoutACoverFileGetsTheDrawnCover() async throws {
        let drawn = Drawings()
        let nowPlaying = SystemNowPlaying(drawCover: { title, author in
            drawn.names.withLock { $0.append("\(title) · \(author ?? "")") }
            return Self.gray(width: 20, height: 30).cgImage
        })
        let center = MPNowPlayingInfoCenter.default()
        var info = NowPlayingDictionaryTests.info
        #expect(info.coverImageURL == nil)

        await nowPlaying.publish(info)
        let artwork = try #require(await Self.artwork(of: center))
        #expect(artwork.bounds.size == CGSize(width: 20, height: 30))
        info.elapsedSeconds = 20
        await nowPlaying.publish(info)
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork === artwork)
        #expect(drawn.names.withLock { $0 } == ["故乡 · 鲁迅"])

        let (cover, image) = try Self.coverFile()
        defer { try? FileManager.default.removeItem(at: cover) }
        info.coverImageURL = cover
        await nowPlaying.publish(info)
        let file = try #require(await Self.artwork(of: center, notBeing: artwork))
        #expect(file.bounds.size == image.size)
        #expect(drawn.names.withLock { $0 }.count == 1)
        await nowPlaying.clear()

        let undrawn = SystemNowPlaying()
        info.coverImageURL = nil
        await undrawn.publish(info)
        #expect(await Self.artwork(of: center, waiting: .milliseconds(500)) == nil)
        await undrawn.clear()
    }

    @Test func theArtworksSourceIsTheCoverFileElseTheTitleAndAuthor() {
        var info = NowPlayingDictionaryTests.info
        #expect(SystemNowPlaying.coverSource(of: info, drawsCovers: true) == .drawn(title: "故乡", author: "鲁迅"))
        #expect(SystemNowPlaying.coverSource(of: info, drawsCovers: false) == nil)
        let url = URL(fileURLWithPath: "/tmp/cover.jpg")
        info.coverImageURL = url
        let file = SystemNowPlaying.CoverSource.file(url, title: "故乡", author: "鲁迅")
        #expect(SystemNowPlaying.coverSource(of: info, drawsCovers: true) == file)
        #expect(SystemNowPlaying.coverSource(of: info, drawsCovers: false) == file)
    }

    /// A cover file that can't be read (cut short, not an image) gets the drawn cover, as
    /// the app and Shortcuts show for it; with no drawing given, no artwork.
    @Test func aCoverFileThatCantBeReadGetsTheDrawnCover() async throws {
        let broken = FileManager.default.temporaryDirectory.appendingPathComponent("nh-cover-\(UUID().uuidString).png")
        try Data("not a picture".utf8).write(to: broken)
        defer { try? FileManager.default.removeItem(at: broken) }
        let drawn = Drawings()
        let nowPlaying = SystemNowPlaying(drawCover: { title, author in
            drawn.names.withLock { $0.append("\(title) · \(author ?? "")") }
            return Self.gray(width: 20, height: 30).cgImage
        })
        let center = MPNowPlayingInfoCenter.default()
        var info = NowPlayingDictionaryTests.info
        info.coverImageURL = broken

        await nowPlaying.publish(info)
        let artwork = try #require(await Self.artwork(of: center))
        #expect(artwork.bounds.size == CGSize(width: 20, height: 30))
        #expect(drawn.names.withLock { $0 } == ["故乡 · 鲁迅"])
        await nowPlaying.clear()

        let undrawn = SystemNowPlaying()
        await undrawn.publish(info)
        #expect(await Self.artwork(of: center, waiting: .milliseconds(500)) == nil)
        await undrawn.clear()
    }

    /// The books drawn, as "title · author".
    private final class Drawings: Sendable {
        let names = Mutex<[String]>([])
    }

    /// A gray picture of the size given, at scale 1.
    private nonisolated static func gray(width: CGFloat, height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// A 40 x 60 gray PNG in the temporary directory.
    private static func coverFile() throws -> (URL, UIImage) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nh-cover-\(UUID().uuidString).png")
        let image = gray(width: 40, height: 60)
        try #require(image.pngData()).write(to: url)
        return (url, image)
    }

    /// The artwork shown, once it is there and is not `notBeing` (nil after `waiting`).
    private static func artwork(
        of center: MPNowPlayingInfoCenter, notBeing earlier: MPMediaItemArtwork? = nil, waiting: Duration = .seconds(2)
    ) async -> MPMediaItemArtwork? {
        let end = ContinuousClock.now + waiting
        while ContinuousClock.now < end {
            if let artwork = center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork,
                artwork !== earlier
            {
                return artwork
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    /// PLAN 6.9: `.playback`, `.spokenAudio`; asking again while active changes nothing, and
    /// Play with Other Apps (decision 151) changes only the option.
    @Test func theSessionIsActivatedForSpokenAudio() async throws {
        let session = SystemAudioSession()
        let diagnostics = InMemoryDiagnostics()
        for mixes in [false, false, true, false] {
            try await session.activate(mixesWithOthers: mixes, diagnostics: diagnostics)
            #expect(AVAudioSession.sharedInstance().category == .playback)
            #expect(AVAudioSession.sharedInstance().mode == .spokenAudio)
            #expect(AVAudioSession.sharedInstance().categoryOptions == (mixes ? .mixWithOthers : []))
        }
        await session.deactivate(diagnostics: diagnostics)
        let operations = diagnostics.events.compactMap { event -> LifecycleDiagnostic.SessionOperation? in
            guard case .lifecycle(let entry) = event else { return nil }
            return entry.sessionOperation
        }
        #expect(operations.map(\.stage) == [.activate, .activate, .activate, .activate, .deactivate])
        #expect(operations.map(\.after.options).prefix(4) == [0, 0, AVAudioSession.CategoryOptions.mixWithOthers.rawValue, 0])
    }
}
#endif
