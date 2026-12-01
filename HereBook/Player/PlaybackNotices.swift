import Foundation
import ListeningCoordinator
import Observation
import SwiftUI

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
            notice: model.playing.notice, source: model.playing.source,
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
