import CoreModel
import Foundation
import ListeningCoordinator
import Testing
import TTSPlanning
@testable import HereBook

/// Play First's words and the notice's behavior (owner, FINAL v4; design-3 §7.4, §7.6, §8.9;
/// C7): the notices, the status line, the Play First footer, the storage confirmations, and
/// which notice shows (once announced, held under VoiceOver or Switch Control).
@MainActor
struct PlayFirstTextTests {
    private let xiaoxiao = DownloadAudioLabel(downloadID: DownloadID(rawValue: "d1"), voiceName: "Xiaoxiao", speed: 1.2)

    private func english(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_US")
        return String(localized: resource)
    }

    private func notice(_ kind: SourceNotice.Kind, id: UInt64 = 1) -> SourceNotice {
        SourceNotice(kind: kind, download: xiaoxiao, id: id)
    }

    // MARK: - The notices

    @Test func everyNoticeKindHasItsText() {
        let expected: [(SourceNotice.Kind, String)] = [
            (.startsAfterDownload(.speed), "Your new speed starts after the downloaded part."),
            (.startsAfterDownload(.voice), "Your new voice starts after the downloaded part."),
            (.downloadBypassed(.speed), "Your download (Xiaoxiao 1.2×) plays only offline now. Online uses your new speed."),
            (.downloadBypassed(.voice), "Your download (Xiaoxiao 1.2×) plays only offline now. Online uses your new voice."),
            (.playingDownload(.offline), "Offline: playing your download (Xiaoxiao 1.2×)."),
            (.playingDownload(.outOfQuota), "Out of free characters: playing your download (Xiaoxiao 1.2×)."),
        ]
        for (kind, text) in expected {
            #expect(english(PlaybackNoticeText.text(for: notice(kind))) == text)
        }
    }

    /// The catalog keys integration merges zh-Hans into (strings-s4-playfirst.json).
    @Test func noticeKeysTakeTheVoiceAndSpeedAsArguments() {
        #expect(PlaybackNoticeText.text(for: notice(.downloadBypassed(.speed))).key
            == "Your download (%@ %@) plays only offline now. Online uses your new speed.")
        #expect(PlaybackNoticeText.text(for: notice(.playingDownload(.offline))).key
            == "Offline: playing your download (%@ %@).")
        #expect(PlaybackNoticeText.text(for: notice(.startsAfterDownload(.speed))).key
            == "Your new speed starts after the downloaded part.")
    }

    /// No notice says "Earlier Audio", "Short-term Buffer" or "Playback Order" (C2).
    @Test func noNoticeNamesARemovedSource() {
        let kinds: [SourceNotice.Kind] = [
            .startsAfterDownload(.speed), .startsAfterDownload(.voice), .downloadBypassed(.speed),
            .downloadBypassed(.voice), .playingDownload(.offline), .playingDownload(.outOfQuota),
        ]
        for kind in kinds {
            let text = english(PlaybackNoticeText.text(for: notice(kind)))
            for removed in ["Earlier Audio", "earlier audio", "Short-term", "Playback Order"] {
                #expect(!text.contains(removed))
            }
            #expect(!PlaybackNoticeText.symbol(for: kind).isEmpty)
        }
    }

    @Test func aWholeSpeedReadsWithoutDecimals() {
        let label = DownloadAudioLabel(downloadID: DownloadID(rawValue: "d2"), voiceName: "Yunxi", speed: 1)
        let offline = SourceNotice(kind: .playingDownload(.offline), download: label, id: 1)
        #expect(english(PlaybackNoticeText.text(for: offline)) == "Offline: playing your download (Yunxi 1×).")
        #expect(english(PlayerSourceLine.text(for: .download(label))) == "From download · Yunxi 1×")
    }

    // MARK: - The status line

    @Test func theStatusLineNamesTheDownloadsVoiceAndSpeed() {
        let line = PlayerSourceLine.text(for: .download(xiaoxiao))
        #expect(english(line) == "From download · Xiaoxiao 1.2×")
        #expect(line.key == "From download · %@ %@")
    }

    // MARK: - Play First

    @Test func playFirstHasTwoOptionsWithCurrentFirst() {
        #expect(PlayFirst.allCases == [.current, .downloads])
        #expect(PlayFirst.default == .current)
        #expect(english(PlayFirstText.name(of: .current)) == "Current")
        #expect(english(PlayFirstText.name(of: .downloads)) == "Downloads")
    }

    /// "Current" has its own key: the catalog's "Current" is the contents' 当前位置.
    @Test func currentHasItsOwnKey() {
        #expect(PlayFirstText.name(of: .current).key == "Play First: Current")
        #expect(PlayFirstText.name(of: .downloads).key == "Downloads")
    }

    @Test func theFooterHasOneLinePerOption() {
        #expect(english(PlayFirstText.footer(of: .current))
            == "Current: your voice and speed, from stored audio or the cloud. When the cloud can't play, such as offline or out of free characters, a download plays, then the on-device voice.")
        #expect(english(PlayFirstText.footer(of: .downloads))
            == "Downloads: a download that has the sentence plays first, whatever voice or speed it was made with. This saves free characters.")
    }

    // MARK: - Settings → Storage

    @Test func theStorageConfirmationsNameTheSizeAndWhatStays() {
        let size = StorageText.size(300_000_000)
        #expect(english(StorageText.confirmation(.kept, byteCount: 300_000_000))
            == "Delete \(size) of kept audio? Downloads and the audio you're about to hear stay.")
        #expect(english(StorageText.confirmation(.other, byteCount: 300_000_000))
            == "Delete \(size) of other stored audio? Downloads and the audio you're about to hear stay.")
        #expect(StorageText.confirmation(.kept, byteCount: 1).key
            == "Delete %@ of kept audio? Downloads and the audio you're about to hear stay.")
    }

    @Test func theStorageRowsHaveTheirNames() {
        #expect(english(StorageText.name(of: .kept)) == "Kept Audio")
        #expect(english(StorageText.name(of: .other)) == "Other Stored Audio")
    }

    // MARK: - Which notice shows

    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func aNoticeShowsAndIsAnnouncedOnce() {
        var state = PlaybackNoticeState()
        let first = notice(.startsAfterDownload(.speed), id: 1)
        #expect(state.receive(first, source: nil, holds: false, now: start) == first)
        #expect(state.shown == first)
        // The same notice again (another screen feeding it): no second announcement.
        #expect(state.receive(first, source: nil, holds: false, now: start + 1) == nil)
        #expect(state.shown == first)
        // A new notice is announced.
        let second = notice(.startsAfterDownload(.voice), id: 2)
        #expect(state.receive(second, source: nil, holds: false, now: start + 2) == second)
        #expect(state.shown == second)
    }

    @Test func withoutAssistiveTechnologyTheNoticeGoesWithTheSnapshots() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.startsAfterDownload(.speed)), source: .download(xiaoxiao), holds: false, now: start)
        _ = state.receive(nil, source: .download(xiaoxiao), holds: false, now: start + 6)
        #expect(state.shown == nil)
    }

    /// Under VoiceOver or Switch Control the notice stays after the snapshot's 6 s, until
    /// Dismiss; it doesn't come back for the same notice.
    @Test func underVoiceOverItStaysUntilDismissed() {
        var state = PlaybackNoticeState()
        let shown = notice(.startsAfterDownload(.speed), id: 7)
        _ = state.receive(shown, source: .download(xiaoxiao), holds: true, now: start)
        _ = state.receive(nil, source: .download(xiaoxiao), holds: true, now: start + 6)
        #expect(state.shown == shown)
        _ = state.receive(nil, source: .download(xiaoxiao), holds: true, now: start + 60)
        #expect(state.shown == shown)
        state.dismiss()
        #expect(state.shown == nil)
        // A late snapshot that still holds it doesn't bring it back.
        #expect(state.receive(shown, source: .download(xiaoxiao), holds: true, now: start + 61) == nil)
        #expect(state.shown == nil)
    }

    /// It still goes at once when the new settings are heard: the snapshot clears it before
    /// its 6 s, or the download stops playing.
    @Test func underVoiceOverItGoesWhenTheNewSettingsAreHeard() {
        var early = PlaybackNoticeState()
        _ = early.receive(notice(.downloadBypassed(.speed)), source: nil, holds: true, now: start)
        _ = early.receive(nil, source: nil, holds: true, now: start + 2)
        #expect(early.shown == nil)

        var held = PlaybackNoticeState()
        _ = held.receive(notice(.startsAfterDownload(.speed)), source: .download(xiaoxiao), holds: true, now: start)
        _ = held.receive(nil, source: .download(xiaoxiao), holds: true, now: start + 6)
        #expect(held.shown != nil)
        _ = held.receive(nil, source: nil, holds: true, now: start + 30)
        #expect(held.shown == nil)
    }

    @Test func turningVoiceOverOffLetsAHeldNoticeGo() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.playingDownload(.offline)), source: .download(xiaoxiao), holds: true, now: start)
        _ = state.receive(nil, source: .download(xiaoxiao), holds: true, now: start + 6)
        #expect(state.shown != nil)
        _ = state.receive(nil, source: .download(xiaoxiao), holds: false, now: start + 7)
        #expect(state.shown == nil)
    }

    @Test func aNewNoticeReplacesAHeldOne() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.startsAfterDownload(.speed), id: 1), source: .download(xiaoxiao), holds: true, now: start)
        _ = state.receive(nil, source: .download(xiaoxiao), holds: true, now: start + 6)
        let next = notice(.startsAfterDownload(.voice), id: 2)
        #expect(state.receive(next, source: .download(xiaoxiao), holds: true, now: start + 8) == next)
        #expect(state.shown == next)
    }

    /// A screen that appears after the snapshot cleared shows nothing (no notice to hold).
    @Test func nothingShowsWithNoNotice() {
        var state = PlaybackNoticeState()
        #expect(state.receive(nil, source: .download(xiaoxiao), holds: true, now: start) == nil)
        #expect(state.shown == nil)
        state.dismiss()
        #expect(state.shown == nil)
    }

    #if DEBUG
        /// `-HBShowNotice` kinds.
        @Test func theDebugPreviewKnowsEveryKind() {
            let kinds = ["startsAfterDownload", "startsAfterDownloadVoice", "downloadBypassed", "downloadBypassedVoice", "offline", "outOfQuota"]
            let made = kinds.compactMap { NoticeDebug.notice(kind: $0, id: 1)?.kind }
            #expect(made == [
                .startsAfterDownload(.speed), .startsAfterDownload(.voice), .downloadBypassed(.speed),
                .downloadBypassed(.voice), .playingDownload(.offline), .playingDownload(.outOfQuota),
            ])
            #expect(NoticeDebug.notice(kind: "earlierAudio", id: 1) == nil)
        }
    #endif
}
