import CoreModel
import Foundation
import ListeningCoordinator
import ListeningShared
import Testing
import TTSPlanning
@testable import NovelHere

/// Play First's words and the notice's behavior (owner, FINAL v4; design-3 §7.4, §7.6, §8.9;
/// C7): the notices, the status line, the Play First footer, the storage confirmations, and
/// which notice shows (once announced, held under VoiceOver or Switch Control).
@MainActor
struct PlayFirstTextTests {
    private let xiaoxiao = FallbackAudioLabel(downloadID: DownloadID(rawValue: "d1"), voiceName: "Xiaoxiao", speed: 1.2)

    private func english(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_US")
        return String(localized: resource)
    }

    private func notice(_ kind: SourceNotice.Kind, id: UInt64 = 1) -> SourceNotice {
        SourceNotice(kind: kind, fallback: xiaoxiao, id: id)
    }

    // MARK: - The notices

    @Test func everyNoticeKindHasItsText() {
        let expected: [(SourceNotice.Kind, String)] = [
            (.startsAfterDownload(.speed), "Your new speed starts after the downloaded part."),
            (.startsAfterDownload(.voice), "Your new voice starts after the downloaded part."),
            (.downloadBypassed(.speed), "Your download (Xiaoxiao 1.2×) plays only offline now. Online uses your new speed."),
            (.downloadBypassed(.voice), "Your download (Xiaoxiao 1.2×) plays only offline now. Online uses your new voice."),
            (.playingDownload(.offline), "Offline: playing your download (Xiaoxiao 1.2×)."),
            (.playingDownload(.outOfQuota), "Out of quota: playing your download (Xiaoxiao 1.2×)."),
            (.startsAfterBuffer(.speed), "Your new speed starts after the short-term buffer."),
            (.startsAfterBuffer(.voice), "Your new voice starts after the short-term buffer."),
            (.playingBuffer(.offline), "Offline: playing the short-term buffer (Xiaoxiao 1.2×)."),
            (.playingBuffer(.outOfQuota), "Out of quota: playing the short-term buffer (Xiaoxiao 1.2×)."),
        ]
        for (kind, text) in expected {
            #expect(english(PlaybackNoticeText.text(for: notice(kind))) == text)
            #expect(!PlaybackNoticeText.symbol(for: kind).isEmpty)
        }
    }

    /// requests-6 decision 51: the Short-term Buffer's own notices and status line; an Azure
    /// voice name loses its locale and "Neural".
    @Test func theBufferHasItsNoticesAndStatusLine() {
        let buffer = FallbackAudioLabel(origin: .buffer, voiceName: "zh-CN-XiaoxiaoNeural", speed: 1)
        #expect(english(PlayerSourceLine.text(for: .buffer(buffer))) == "From short-term buffer · Xiaoxiao 1×")
        #expect(PlayerSourceLine.text(for: .buffer(buffer)).key == "From short-term buffer · %@ %@")
        let offline = SourceNotice(kind: .playingBuffer(.offline), fallback: buffer, id: 1)
        #expect(english(PlaybackNoticeText.text(for: offline)) == "Offline: playing the short-term buffer (Xiaoxiao 1×).")
        #expect(PlaybackNoticeText.text(for: offline).key == "Offline: playing the short-term buffer (%@ %@).")
        #expect(PlayerFormat.voiceName("zh-CN-XiaoxiaoMultilingualNeural") == "XiaoxiaoMultilingual")
        #expect(PlayerFormat.voiceName("晓晓") == "晓晓")
        #expect(PlayerFormat.voiceName("Xiaoxiao") == "Xiaoxiao")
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

    /// No download notice says "Earlier Audio", "Short-term Buffer" or "Playback Order" (C2).
    @Test func noDownloadNoticeNamesAnotherSource() {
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
        let label = FallbackAudioLabel(downloadID: DownloadID(rawValue: "d2"), voiceName: "Yunxi", speed: 1)
        let offline = SourceNotice(kind: .playingDownload(.offline), fallback: label, id: 1)
        #expect(english(PlaybackNoticeText.text(for: offline)) == "Offline: playing your download (Yunxi 1×).")
        #expect(english(PlayerSourceLine.text(for: .download(label))) == "From download · Yunxi 1×")
    }

    // MARK: - The status line

    @Test func theStatusLineNamesTheDownloadsVoiceAndSpeed() {
        let line = PlayerSourceLine.text(for: .download(xiaoxiao))
        #expect(english(line) == "From download · Xiaoxiao 1.2×")
        #expect(line.key == "From download · %@ %@")
    }

    // MARK: - Play First (requests-6 decision 51)

    @Test func playFirstHasThreeSourcesWithCurrentFirst() {
        #expect(PlayFirstOrder.default.sources == [.current, .buffer, .downloads])
        #expect(english(PlayFirstText.name(of: .current)) == "Current")
        #expect(english(PlayFirstText.name(of: .buffer)) == "Short-term Buffer")
        #expect(english(PlayFirstText.name(of: .downloads)) == "Downloads")
        #expect(english(PlayFirstText.summary(of: .default)) == "Current, Short-term Buffer, Downloads")
        #expect(english(PlayFirstText.summary(of: PlayFirstOrder([.downloads, .current, .buffer])))
            == "Downloads, Current, Short-term Buffer")
    }

    /// "Current" has its own key: the catalog's "Current" is the contents' 当前位置.
    @Test func currentHasItsOwnKey() {
        #expect(PlayFirstText.name(of: .current).key == "Play First: Current")
        #expect(PlayFirstText.name(of: .buffer).key == "Short-term Buffer")
        #expect(PlayFirstText.name(of: .downloads).key == "Downloads")
    }

    @Test func theFooterHasOneLinePerSourceAndTheRule() {
        #expect(english(PlayFirstText.footer(of: .current))
            == "Current: your voice at its speed, from stored audio, a download made with them, or the server.")
        #expect(english(PlayFirstText.footer(of: .buffer))
            == "Short-term Buffer: audio buffered earlier with another voice or speed.")
        #expect(english(PlayFirstText.footer(of: .downloads))
            == "Downloads: downloads made with another voice or speed.")
        #expect(english(PlayFirstText.general).hasPrefix("For each sentence, the first source in this order that has it plays"))
    }

    /// Every key requests-6 adds is in the catalog with its zh-Hans (design-6 §7).
    @Test func everyNewKeyHasItsChinese() throws {
        let path = try #require(Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        for (key, chinese) in Self.requests6Strings {
            #expect(bundle.localizedString(forKey: key, value: "\u{0}", table: nil) == chinese, "\(key)")
        }
    }

    /// design-6 §7's table.
    static let requests6Strings: [String: String] = [
        "Short-term Buffer": "短期缓冲",
        "Current: your voice at its speed, from stored audio, a download made with them, or the server.":
            "当前设置：当前语音及其语速，来自已存储的音频、用它们制作的离线下载或服务器。",
        "Short-term Buffer: audio buffered earlier with another voice or speed.": "短期缓冲：之前用其他语音或语速缓冲的音频。",
        "Downloads: downloads made with another voice or speed.": "离线下载：用其他语音或语速制作的离线下载。",
        "For each sentence, the first source in this order that has it plays; when the server voice can't play, such as offline or out of quota, the next one plays at once. The on-device voice reads what none of them has.":
            "每一句由排在最前、且有该句音频的来源播放；服务器语音无法播放时（例如离线或额度用完），立即改用下一个来源。以上都没有的内容由本地语音朗读。",
        "Reset to Default": "恢复默认顺序",
        "Move Up": "上移",
        "Move Down": "下移",
        "From short-term buffer · %@ %@": "来自短期缓冲 · %1$@ %2$@",
        "Your new speed starts after the short-term buffer.": "短期缓冲播完后，新语速才生效。",
        "Your new voice starts after the short-term buffer.": "短期缓冲播完后，新语音才生效。",
        "Offline: playing the short-term buffer (%@ %@).": "离线：正在播放短期缓冲（%1$@ %2$@）。",
        "Out of quota: playing the short-term buffer (%@ %@).": "额度已用完：正在播放短期缓冲（%1$@ %2$@）。",
        "When you let go, the current sentence starts again at the new speed.": "松手后，当前句子会以新语速重新开始。",
        "Offline, downloads and buffered audio play at the speed they were made.": "离线时，离线下载和缓冲的音频按制作时的语速播放。",
        "Clear audio buffered at other speeds?": "清除以其他语速缓冲的音频？",
        "%@ of this book, before and after where you are. Downloads aren't affected.": "本书当前位置前后共 %@。离线下载不受影响。",
        "Clear Buffered Audio": "清除缓冲音频",
        "Changing the voice, speed, pitch, style, role, speaking language or quality makes new audio. Audio made before is kept as the short-term buffer.":
            "更改语音、语速、音调、风格、角色、朗读语言或音质会生成新的音频。之前生成的音频会保留为短期缓冲。",
        "On-device voices read at this speed.": "本地语音以此语速朗读。",
        "%@, %@, %@": "%1$@、%2$@、%3$@",
    ]

    // MARK: - Settings → Storage

    @Test func theStorageConfirmationsNameTheSizeAndWhatStays() {
        let size = ByteCountText.string(300_000_000)
        #expect(english(StorageText.confirmation(.behind, byteCount: 300_000_000))
            == "Delete \(size) from Keep Behind? Downloads and the audio you’re about to hear stay.")
        #expect(english(StorageText.confirmation(.ahead, byteCount: 300_000_000))
            == "Delete \(size) from Buffer Ahead? Downloads and the audio you’re about to hear stay.")
        #expect(StorageText.confirmation(.behind, byteCount: 1).key
            == "Delete %@ from Keep Behind? Downloads and the audio you're about to hear stay.")
    }

    @Test func theStorageRowsHaveTheirNames() {
        #expect(english(StorageText.name(of: .behind)) == "Keep Behind")
        #expect(english(StorageText.name(of: .ahead)) == "Buffer Ahead")
    }

    // MARK: - Which notice shows

    @Test func aNoticeShowsAndIsAnnouncedOnce() {
        var state = PlaybackNoticeState()
        let first = notice(.startsAfterDownload(.speed), id: 1)
        #expect(state.receive(first, expiredID: nil, source: nil, holds: false) == first)
        #expect(state.shown == first)
        // The same notice again (another screen feeding it): no second announcement.
        #expect(state.receive(first, expiredID: nil, source: nil, holds: false) == nil)
        #expect(state.shown == first)
        // A new notice is announced.
        let second = notice(.startsAfterDownload(.voice), id: 2)
        #expect(state.receive(second, expiredID: nil, source: nil, holds: false) == second)
        #expect(state.shown == second)
    }

    @Test func withoutAssistiveTechnologyTheNoticeGoesWithTheSnapshots() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.startsAfterDownload(.speed)), expiredID: nil, source: .download(xiaoxiao), holds: false)
        _ = state.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: false)
        #expect(state.shown == nil)
    }

    /// Under VoiceOver or Switch Control the notice stays after its time ran out, until
    /// Dismiss; it doesn't come back for the same notice.
    @Test func underVoiceOverItStaysUntilDismissed() {
        var state = PlaybackNoticeState()
        let shown = notice(.startsAfterDownload(.speed), id: 7)
        _ = state.receive(shown, expiredID: nil, source: .download(xiaoxiao), holds: true)
        _ = state.receive(nil, expiredID: 7, source: .download(xiaoxiao), holds: true)
        #expect(state.shown == shown)
        _ = state.receive(nil, expiredID: 7, source: .download(xiaoxiao), holds: true)
        #expect(state.shown == shown)
        state.dismiss()
        #expect(state.shown == nil)
        // A late snapshot that still holds it doesn't bring it back.
        #expect(state.receive(shown, expiredID: nil, source: .download(xiaoxiao), holds: true) == nil)
        #expect(state.shown == nil)
    }

    /// It still goes at once when what it says ends, however late: the snapshot clears it
    /// without naming it as expired (new settings heard, a stop, another book), the expired
    /// one stops being named, or the download stops playing.
    @Test func underVoiceOverItGoesWhenItIsNoLongerTrue() {
        var heard = PlaybackNoticeState()
        _ = heard.receive(notice(.downloadBypassed(.speed)), expiredID: nil, source: nil, holds: true)
        _ = heard.receive(nil, expiredID: nil, source: nil, holds: true)
        #expect(heard.shown == nil)

        var stopped = PlaybackNoticeState()
        _ = stopped.receive(notice(.startsAfterDownload(.speed)), expiredID: nil, source: .download(xiaoxiao), holds: true)
        _ = stopped.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: true)
        #expect(stopped.shown != nil)
        _ = stopped.receive(nil, expiredID: nil, source: .download(xiaoxiao), holds: true)
        #expect(stopped.shown == nil)

        var held = PlaybackNoticeState()
        _ = held.receive(notice(.startsAfterDownload(.speed)), expiredID: nil, source: .download(xiaoxiao), holds: true)
        _ = held.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: true)
        #expect(held.shown != nil)
        _ = held.receive(nil, expiredID: 1, source: nil, holds: true)
        #expect(held.shown == nil)
    }

    /// An earlier notice's expiry doesn't hold a later one.
    @Test func onlyTheExpiredNoticeIsHeld() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.startsAfterDownload(.speed), id: 2), expiredID: 1, source: .download(xiaoxiao), holds: true)
        _ = state.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: true)
        #expect(state.shown == nil)
    }

    @Test func turningVoiceOverOffLetsAHeldNoticeGo() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.playingDownload(.offline)), expiredID: nil, source: .download(xiaoxiao), holds: true)
        _ = state.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: true)
        #expect(state.shown != nil)
        _ = state.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: false)
        #expect(state.shown == nil)
    }

    @Test func aNewNoticeReplacesAHeldOne() {
        var state = PlaybackNoticeState()
        _ = state.receive(notice(.startsAfterDownload(.speed), id: 1), expiredID: nil, source: .download(xiaoxiao), holds: true)
        _ = state.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: true)
        let next = notice(.startsAfterDownload(.voice), id: 2)
        #expect(state.receive(next, expiredID: nil, source: .download(xiaoxiao), holds: true) == next)
        #expect(state.shown == next)
    }

    /// A screen that appears after the snapshot cleared shows nothing (no notice to hold).
    @Test func nothingShowsWithNoNotice() {
        var state = PlaybackNoticeState()
        #expect(state.receive(nil, expiredID: 1, source: .download(xiaoxiao), holds: true) == nil)
        #expect(state.shown == nil)
        state.dismiss()
        #expect(state.shown == nil)
    }

    #if DEBUG
        /// `-NHShowNotice` kinds.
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
