import Foundation
import ListeningCoordinator
import Observation
import SwiftUI

/// The Play First notice (owner, FINAL v4; design-3 §8.9 as C7 adapts it): a small opaque
/// capsule with the text and a "Play First" button, after a voice or speed change that is
/// not heard at once, or when a download starts playing because the cloud can't.
///
/// It never blocks. Where it shows: the full player under the transport controls, 听书 under
/// the voice row, and the reader's footer band (s4-reader), each fed by
/// `playbackNoticeUpdates()` and showing `PlaybackNotices.shared.shown`. Reduce Motion gives
/// a fade. Under VoiceOver or Switch Control it gets a "Dismiss" button and stays until
/// dismissed (a control that goes after 6 s can't be reached in time; WCAG 2.2.1).
struct PlaybackNoticeBanner: View {
    let notice: SourceNotice
    /// Opens Play First (`PlayFirstSheet`).
    let onPlayFirst: () -> Void
    /// The Dismiss button, shown while the notice stays until dismissed.
    let onDismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let holds = PlaybackNotices.holdsUntilDismissed(voiceOver: voiceOver, switchControl: switchControl)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    HStack(spacing: 10) { buttons(holds: holds) }
                }
            } else {
                HStack(spacing: 12) {
                    message
                    Spacer(minLength: 0)
                    VStack(spacing: 6) { buttons(holds: holds) }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.separator, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private var message: some View {
        Label {
            Text(PlaybackNoticeText.text(for: notice))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: PlaybackNoticeText.symbol(for: notice.kind))
                .foregroundStyle(.tint)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func buttons(holds: Bool) -> some View {
        Button("Play First", action: onPlayFirst)
            .buttonStyle(.bordered)
            .controlSize(.small)
        if holds {
            Button("Dismiss", action: onDismiss)
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
    }
}

/// The notice's words (design-3 §8.9's table as FINAL v4 keeps it; C7; requests-6 decision
/// 51's buffer notices) and its symbol.
enum PlaybackNoticeText {
    static func text(for notice: SourceNotice) -> LocalizedStringResource {
        let voice = PlayerFormat.voiceName(notice.fallback.voiceName)
        let speed = PlayerFormat.rate(notice.fallback.speed)
        switch notice.kind {
        case .startsAfterDownload(.speed):
            return LocalizedStringResource(
                "Your new speed starts after the downloaded part.",
                comment: "Notice after a speed change while Play First is Downloads and a download covers what's next.")
        case .startsAfterDownload(.voice):
            return LocalizedStringResource(
                "Your new voice starts after the downloaded part.",
                comment: "Notice after a voice change while Play First is Downloads and a download covers what's next.")
        case .downloadBypassed(.speed):
            return LocalizedStringResource(
                "Your download (\(voice) \(speed)) plays only offline now. Online uses your new speed.",
                comment: "Notice after a speed change online under Play First Current, when a download made with the earlier settings covers what's next: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .downloadBypassed(.voice):
            return LocalizedStringResource(
                "Your download (\(voice) \(speed)) plays only offline now. Online uses your new voice.",
                comment: "Notice after a voice change online under Play First Current, when a download made with the earlier settings covers what's next: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .playingDownload(.offline):
            return LocalizedStringResource(
                "Offline: playing your download (\(voice) \(speed)).",
                comment: "Notice when the cloud can't play for lack of internet and a download plays: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .playingDownload(.outOfQuota):
            return LocalizedStringResource(
                "Out of free characters: playing your download (\(voice) \(speed)).",
                comment: "Notice when every cloud voice is out of free characters and a download plays: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .startsAfterBuffer(.speed):
            return LocalizedStringResource(
                "Your new speed starts after the short-term buffer.",
                comment: "Notice after a speed change while Play First puts the short-term buffer above Current and it covers what's next.")
        case .startsAfterBuffer(.voice):
            return LocalizedStringResource(
                "Your new voice starts after the short-term buffer.",
                comment: "Notice after a voice change while Play First puts the short-term buffer above Current and it covers what's next.")
        case .playingBuffer(.offline):
            return LocalizedStringResource(
                "Offline: playing the short-term buffer (\(voice) \(speed)).",
                comment: "Notice when the cloud can't play for lack of internet and audio buffered earlier with another voice or speed plays: its voice and speed, such as “Xiaoxiao 1×”.")
        case .playingBuffer(.outOfQuota):
            return LocalizedStringResource(
                "Out of free characters: playing the short-term buffer (\(voice) \(speed)).",
                comment: "Notice when every cloud voice is out of free characters and audio buffered earlier with another voice or speed plays: its voice and speed, such as “Xiaoxiao 1×”.")
        }
    }

    static func symbol(for kind: SourceNotice.Kind) -> String {
        switch kind {
        case .startsAfterDownload, .downloadBypassed: "arrow.down.circle"
        case .startsAfterBuffer: "clock.arrow.circlepath"
        case .playingDownload(.offline), .playingBuffer(.offline): "wifi.slash"
        case .playingDownload(.outOfQuota), .playingBuffer(.outOfQuota): "exclamationmark.circle"
        }
    }
}

// MARK: - Which notice shows

/// The notice every screen shows, one for the whole app: the snapshot's notice while it is
/// there; under VoiceOver or Switch Control also after the snapshot's 6 s are up, until
/// Dismiss. One announcement per notice, wherever it shows first.
struct PlaybackNoticeState: Equatable {
    /// What the screens show.
    private(set) var shown: SourceNotice?
    /// The snapshot's notice as last received, and when it came.
    private var live: SourceNotice?
    private var liveSince: Date?
    private var source: PlayingSource?
    private var dismissedID: UInt64?
    private var announcedID: UInt64?

    /// The coordinator clears a notice `SourceNotice.displaySeconds` after it came; a clear
    /// sooner than this before that time means the new settings were heard.
    static let timingSlack: TimeInterval = 0.75

    /// Takes the snapshot's notice and source; returns a notice to announce (once per id).
    /// - `holds`: VoiceOver or Switch Control is on; the notice stays until `dismiss()`.
    ///   It still goes at once when the new settings are heard: the snapshot clears it
    ///   before its time, or the download that held the new settings back stops playing.
    mutating func receive(
        _ notice: SourceNotice?, source newSource: PlayingSource?, holds: Bool, now: Date
    ) -> SourceNotice? {
        defer { source = newSource }
        if let notice {
            if notice.id != live?.id { liveSince = now }
            live = notice
            guard notice.id != dismissedID else {
                shown = nil
                return nil
            }
            shown = notice
            guard announcedID != notice.id else { return nil }
            announcedID = notice.id
            return notice
        }
        if live != nil {
            let timedOut = liveSince.map { now.timeIntervalSince($0) >= SourceNotice.displaySeconds - Self.timingSlack } ?? true
            live = nil
            liveSince = nil
            if !(holds && timedOut) { shown = nil }
        }
        if shown != nil, !holds || (source != nil && newSource == nil) {
            shown = nil
        }
        return nil
    }

    /// The Dismiss button: the notice goes on every screen and does not come back.
    mutating func dismiss() {
        dismissedID = shown?.id ?? dismissedID
        shown = nil
    }
}

/// The app's one `PlaybackNoticeState`, fed by every screen that shows the notice.
@MainActor
@Observable
final class PlaybackNotices {
    static let shared = PlaybackNotices()

    private(set) var state = PlaybackNoticeState()
    /// The status line's source as last fed (the DEBUG preview's own while it runs).
    private(set) var source: PlayingSource?
    #if DEBUG
        /// `-HBShowNotice`: a notice and a status line with no playback (`NoticeDebug`).
        @ObservationIgnored var preview: NoticeDebug.Preview?
        @ObservationIgnored var lastHolds = false
    #endif

    /// What the screens show.
    var shown: SourceNotice? { state.shown }

    /// Whether the notice stays until dismissed: VoiceOver or Switch Control is on (or the
    /// DEBUG `-HBShowNoticeHold 1`).
    static func holdsUntilDismissed(voiceOver: Bool, switchControl: Bool) -> Bool {
        #if DEBUG
            if NoticeDebug.forcesHold { return true }
        #endif
        return voiceOver || switchControl
    }

    func update(notice: SourceNotice?, source: PlayingSource?, holds: Bool, now: Date = .now) {
        var notice = notice
        var source = source
        #if DEBUG
            lastHolds = holds
            if let preview {
                notice = preview.isShowing(now: now) ? preview.notice : nil
                source = preview.source
            }
        #endif
        self.source = source
        if let announced = state.receive(notice, source: source, holds: holds, now: now) {
            AccessibilityNotification.Announcement(String(localized: PlaybackNoticeText.text(for: announced))).post()
        }
    }

    func dismiss() {
        state.dismiss()
    }
}

extension View {
    /// Feeds `PlaybackNotices.shared` from the snapshot and the accessibility settings. Every
    /// screen that shows `PlaybackNoticeBanner` or `PlayerSourceLine` uses it.
    func playbackNoticeUpdates() -> some View {
        modifier(PlaybackNoticeFeed())
    }
}

private struct PlaybackNoticeFeed: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    private struct Input: Equatable {
        var notice: SourceNotice?
        var source: PlayingSource?
        var holds: Bool
    }

    func body(content: Content) -> some View {
        let input = Input(
            notice: model.nowPlaying.notice, source: model.nowPlaying.source,
            holds: PlaybackNotices.holdsUntilDismissed(voiceOver: voiceOver, switchControl: switchControl))
        content
            .onChange(of: input, initial: true) { _, input in
                PlaybackNotices.shared.update(notice: input.notice, source: input.source, holds: input.holds)
            }
        #if DEBUG
            .onAppear {
                NoticeDebug.showPreviewIfAsked()
                NoticeDebug.probeAccessibilityIfAsked()
            }
        #endif
    }
}
