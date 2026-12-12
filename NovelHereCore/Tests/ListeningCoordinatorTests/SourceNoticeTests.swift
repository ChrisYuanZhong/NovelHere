import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

/// The notice after a voice or speed change that is not heard at once (design-3 §7.4, §8.9
/// as C7 adapts them to FINAL v4): the pure rule `SourceNotice.after`, and how the
/// coordinator publishes and clears it.
@MainActor @Suite struct SourceNoticeTests {
    static let xiaoxiao = FallbackAudioLabel(downloadID: Fixture.downloadID, voiceName: "Xiaoxiao", speed: 1.2)
    static let yunxi = FallbackAudioLabel(downloadID: DownloadID(rawValue: "download-2"), voiceName: "Yunxi", speed: 1)

    static func covered(_ label: FallbackAudioLabel = xiaoxiao, matchesNew: Bool = false) -> SourceNotice.Sentence {
        SourceNotice.Sentence(fallback: label, fallbackMatchesNewSettings: matchesNew)
    }

    static func previous(_ label: FallbackAudioLabel = yunxi) -> SourceNotice.Sentence {
        SourceNotice.Sentence(fallback: label, previousSettingsDownload: label)
    }

    static let uncovered = SourceNotice.Sentence(fallback: nil)
    static let downloadsFirst = PlayFirstOrder([.downloads, .current, .buffer])
    static let bufferFirst = PlayFirstOrder([.buffer, .current, .downloads])
    static let buffered = FallbackAudioLabel(origin: .buffer, voiceName: "zh-CN-YunxiNeural", speed: 1.5)

    // MARK: - The pure rule

    @Test func downloadsFirstWithADownloadAheadSaysTheChangeStartsAfterIt() {
        for change in SourceNotice.Change.allCases {
            for canPlay in [true, false] {
                let notice = SourceNotice.after(
                    change: change, order: Self.downloadsFirst, cloudCanPlay: canPlay,
                    nextSentences: [Self.covered(), Self.covered(), Self.covered()], cannotPlayReason: .offline, id: 7)
                #expect(notice == SourceNotice(kind: .startsAfterDownload(change), fallback: Self.xiaoxiao, id: 7))
            }
        }
    }

    @Test func currentOnlineBypassesADownloadOfThePreviousSettings() {
        for change in SourceNotice.Change.allCases {
            let notice = SourceNotice.after(
                change: change, order: .default, cloudCanPlay: true,
                nextSentences: [Self.previous(), Self.previous(), Self.previous()])
            #expect(notice?.kind == .downloadBypassed(change))
            #expect(notice?.fallback == Self.yunxi)
        }
    }

    @Test func playsOnlyOfflineNowIsOnlyForCurrentWithTheCloudAbleToPlay() {
        let next = [Self.previous(), Self.previous(), Self.previous()]
        // Current, the cloud can't play: the download plays now, as the offline notice says.
        let offline = SourceNotice.after(
            change: .speed, order: .default, cloudCanPlay: false, nextSentences: next, cannotPlayReason: .offline)
        #expect(offline?.kind == .playingDownload(.offline))
        // Downloads: it plays first, whatever the cloud does.
        let first = SourceNotice.after(change: .speed, order: Self.downloadsFirst, cloudCanPlay: true, nextSentences: next)
        #expect(first?.kind == .startsAfterDownload(.speed))
    }

    @Test func theCloudUnableToPlayNamesOfflineOrOutOfQuota() {
        let next = [Self.covered(), Self.covered()]
        for reason in SourceNotice.CannotPlayReason.allCases {
            let notice = SourceNotice.after(
                change: .voice, order: .default, cloudCanPlay: false, nextSentences: next, cannotPlayReason: reason)
            #expect(notice?.kind == .playingDownload(reason))
            #expect(notice?.fallback == Self.xiaoxiao)
        }
        // Another reason (a server in trouble, a long rate limit): no notice; the status line
        // names the download.
        #expect(SourceNotice.after(change: .voice, order: .default, cloudCanPlay: false, nextSentences: next) == nil)
    }

    @Test func nothingCoveringGivesNoNotice() {
        for order in [PlayFirstOrder.default, Self.downloadsFirst] {
            for canPlay in [true, false] {
                #expect(SourceNotice.after(
                    change: .speed, order: order, cloudCanPlay: canPlay,
                    nextSentences: [Self.uncovered, Self.uncovered, Self.uncovered], cannotPlayReason: .offline) == nil)
                #expect(SourceNotice.after(change: .speed, order: order, cloudCanPlay: canPlay, nextSentences: []) == nil)
            }
        }
    }

    @Test func everyOneOfTheNextThreeMustBeCovered() {
        // The new speed starts after one sentence: no notice.
        #expect(SourceNotice.after(
            change: .speed, order: Self.downloadsFirst, cloudCanPlay: true,
            nextSentences: [Self.covered(), Self.uncovered, Self.covered()]) == nil)
        #expect(SourceNotice.after(
            change: .speed, order: .default, cloudCanPlay: true,
            nextSentences: [Self.previous(), Self.previous(), Self.uncovered]) == nil)
        // Only three are read: a fourth uncovered one does not matter.
        #expect(SourceNotice.after(
            change: .speed, order: Self.downloadsFirst, cloudCanPlay: true,
            nextSentences: [Self.covered(), Self.covered(), Self.covered(), Self.uncovered])?.kind == .startsAfterDownload(.speed))
        // The end of the chapter is near: the sentences there are enough.
        #expect(SourceNotice.after(
            change: .speed, order: Self.downloadsFirst, cloudCanPlay: true, nextSentences: [Self.covered()])?.kind
            == .startsAfterDownload(.speed))
    }

    @Test func aDownloadMadeWithTheNewSettingsIsHeardAsThem() {
        #expect(SourceNotice.after(
            change: .speed, order: Self.downloadsFirst, cloudCanPlay: true,
            nextSentences: [Self.covered(matchesNew: true), Self.covered(matchesNew: true), Self.covered(matchesNew: true)]) == nil)
    }

    /// requests-6 decision 51: the Short-term Buffer has notices of its own.
    @Test func theBufferHasItsOwnNotices() {
        let next = [Self.covered(Self.buffered), Self.covered(Self.buffered), Self.covered(Self.buffered)]
        for change in SourceNotice.Change.allCases {
            let first = SourceNotice.after(change: change, order: Self.bufferFirst, cloudCanPlay: true, nextSentences: next)
            #expect(first?.kind == .startsAfterBuffer(change))
            #expect(first?.fallback == Self.buffered)
        }
        let offline = SourceNotice.after(
            change: .speed, order: .default, cloudCanPlay: false, nextSentences: next, cannotPlayReason: .offline)
        #expect(offline?.kind == .playingBuffer(.offline))
        let quota = SourceNotice.after(
            change: .voice, order: .default, cloudCanPlay: false, nextSentences: next, cannotPlayReason: .outOfQuota)
        #expect(quota?.kind == .playingBuffer(.outOfQuota))
        // Under the default order, online, the buffer is no reason for a notice.
        #expect(SourceNotice.after(change: .speed, order: .default, cloudCanPlay: true, nextSentences: next) == nil)
    }

    // MARK: - In the coordinator

    /// Sentences 0-5 stored for the current voice at 1x, the same audio held by a download
    /// (a download of the current settings), playing sentence 0.
    static func playingWithADownloadOfTheCurrentSettings(order: PlayFirstOrder = .default) async throws -> Harness {
        let harness = Harness(preferences: ListeningPreferences(playFirstOrder: order))
        let chapter = await harness.chapter(0)
        let records = [Fixture.piece(chapter, sentences: 0..<3), Fixture.piece(chapter, sentences: 3..<6)]
        for record in records { harness.pieces.add(record) }
        let download = Fixture.download(chapter, pieces: records, fingerprint: Fixture.voice, voiceName: "Test", speed: 1)
        harness.setAudio(Fixture.audio(chapter, stored: records, fallbacks: [download]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        return harness
    }

    @Test func aSpeedChangeOnlineUnderCurrentSaysTheDownloadPlaysOnlyOfflineNow() async throws {
        let harness = try await Self.playingWithADownloadOfTheCurrentSettings()
        // Playing a download of the current settings is current audio: no status line.
        #expect(harness.coordinator.snapshot.source == nil)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        let notice = try #require(harness.coordinator.snapshot.notice)
        #expect(notice.kind == .downloadBypassed(.speed))
        #expect(notice.fallback == FallbackAudioLabel(downloadID: Fixture.downloadID, voiceName: "Test", speed: 1))
        #expect(notice.id == 1)
        // Shown for 6 s, then cleared.
        await harness.advance(by: 5.9)
        #expect(harness.coordinator.snapshot.notice == notice)
        await harness.advance(by: 0.1)
        #expect(harness.coordinator.snapshot.notice == nil)
    }

    @Test func aDownloadsFirstSpeedChangeSaysTheNewSpeedStartsAfterTheDownload() async throws {
        let harness = Harness(preferences: ListeningPreferences(playFirstOrder: Self.downloadsFirst))
        let chapter = await harness.chapter(0)
        let download = await harness.storeDownload(chapter: 0, [0..<3, 3..<6])
        harness.setAudio(Fixture.audio(chapter, fallbacks: [download.coverage]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.source == .download(Self.xiaoxiao))
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.snapshot.notice?.kind == .startsAfterDownload(.speed))
        #expect(harness.coordinator.snapshot.notice?.fallback == Self.xiaoxiao)
        // A voice switch says it for the voice, as a new notice, once the scheduler names
        // another voice (requests-6 §3.3).
        await harness.coordinator.setVoicePreference(.nextCloud)
        await harness.settle()
        #expect(harness.coordinator.snapshot.notice?.kind == .startsAfterDownload(.speed))
        let other = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3-24k")
        await harness.setLink(LinkStatus(
            activeConfigID: "config-2", activeVoice: other, state: .healthy, outlook: .expected,
            voiceSwitch: harness.coordinator.voiceSwitch))
        #expect(harness.coordinator.snapshot.notice?.kind == .startsAfterDownload(.voice))
        #expect(harness.coordinator.snapshot.notice?.id == 2)
    }

    /// The popover opened on another voice than the one heard now (a failover while it was
    /// open): its speed changes nothing heard, so nothing is said.
    @Test func anotherVoicesSpeedPostsNoNotice() async throws {
        let harness = Harness(preferences: ListeningPreferences(playFirstOrder: Self.downloadsFirst))
        let chapter = await harness.chapter(0)
        let download = await harness.storeDownload(chapter: 0, [0..<3, 3..<6])
        harness.setAudio(Fixture.audio(chapter, fallbacks: [download.coverage]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setRate(1.5, for: .cloud(configID: "config-2"))
        await harness.settle()
        #expect(harness.coordinator.snapshot.speeds.speed(ofConfig: "config-2") == 1.5)
        #expect(harness.coordinator.snapshot.notice == nil)
    }

    @Test func noNoticeInTheBackgroundNorFromTheLockScreen() async throws {
        let harness = try await Self.playingWithADownloadOfTheCurrentSettings()
        await harness.coordinator.handle(.remoteCommand(.changePlaybackRate(1.5)))
        await harness.settle()
        #expect(harness.coordinator.snapshot.rate == 1.5)
        #expect(harness.coordinator.snapshot.notice == nil)

        let background = try await Self.playingWithADownloadOfTheCurrentSettings()
        await background.coordinator.handle(.enteredBackground)
        await background.coordinator.setRate(1.5)
        await background.settle()
        #expect(background.coordinator.snapshot.notice == nil)
    }

    @Test func theNoticeGoesAtOnceWhenTheNewSettingsAreHeard() async throws {
        let harness = try await Self.playingWithADownloadOfTheCurrentSettings()
        let chapter = await harness.chapter(0)
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.coordinator.snapshot.notice?.kind == .downloadBypassed(.speed))
        // The new speed's audio arrives; the next play starts the paused sentence with it.
        let fast = Fixture.piece(chapter, sentences: 0..<6, fingerprint: Fixture.fastVoice)
        harness.pieces.add(fast)
        await harness.publish(Fixture.audio(
            chapter, stored: [fast], revision: 2, fingerprint: Fixture.fastVoice,
            fallbacks: [Fixture.download(
                chapter, pieces: [Fixture.piece(chapter, sentences: 0..<3)], fingerprint: Fixture.voice, voiceName: "Test",
                speed: 1)]))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.pieceID == fast.id)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.notice == nil)
    }
}
