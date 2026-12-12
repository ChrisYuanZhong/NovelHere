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
    private var source: PlayingSource?
    private var dismissedID: UInt64?
    private var announcedID: UInt64?

    /// Takes the snapshot's notice, the id of the notice whose time ran out
    /// (`NowPlayingSnapshot.expiredNoticeID`) and the source; returns a notice to announce
    /// (once per id).
    /// - `holds`: VoiceOver or Switch Control is on; a notice whose time ran out stays until
    ///   `dismiss()`. One that ended for another reason goes at once: its new settings were
    ///   heard, playback stopped or another book opened (the snapshot no longer names it), or
    ///   the download that held the new settings back stopped playing.
    mutating func receive(
        _ notice: SourceNotice?, expiredID: UInt64?, source newSource: PlayingSource?, holds: Bool
    ) -> SourceNotice? {
        defer { source = newSource }
        if let notice {
            guard notice.id != dismissedID else {
                shown = nil
                return nil
            }
            shown = notice
            guard announcedID != notice.id else { return nil }
            announcedID = notice.id
            return notice
        }
        if let held = shown, !holds || held.id != expiredID || (source != nil && newSource == nil) {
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
        /// `-NHShowNotice`: a notice and a status line with no playback (`NoticeDebug`).
        @ObservationIgnored var preview: NoticeDebug.Preview?
        @ObservationIgnored var lastHolds = false
    #endif

    /// What the screens show.
    var shown: SourceNotice? { state.shown }

    /// Whether the notice stays until dismissed: VoiceOver or Switch Control is on (or the
    /// DEBUG `-NHShowNoticeHold 1`).
    static func holdsUntilDismissed(voiceOver: Bool, switchControl: Bool) -> Bool {
        #if DEBUG
            if NoticeDebug.forcesHold { return true }
        #endif
        return voiceOver || switchControl
    }

    func update(notice: SourceNotice?, expiredID: UInt64?, source: PlayingSource?, holds: Bool, now: Date = .now) {
        var notice = notice
        var expiredID = expiredID
        var source = source
        #if DEBUG
            lastHolds = holds
            if let preview {
                let isShowing = preview.isShowing(now: now)
                notice = isShowing ? preview.notice : nil
                expiredID = isShowing ? nil : preview.notice.id
                source = preview.source
            }
        #endif
        self.source = source
        if let announced = state.receive(notice, expiredID: expiredID, source: source, holds: holds) {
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
        var expiredID: UInt64?
        var source: PlayingSource?
        var holds: Bool
    }

    func body(content: Content) -> some View {
        let input = Input(
            notice: model.playing.notice, expiredID: model.playing.expiredNoticeID, source: model.playing.source,
            holds: PlaybackNotices.holdsUntilDismissed(voiceOver: voiceOver, switchControl: switchControl))
        content
            .onChange(of: input, initial: true) { _, input in
                PlaybackNotices.shared.update(
                    notice: input.notice, expiredID: input.expiredID, source: input.source, holds: input.holds)
            }
        #if DEBUG
            .onAppear {
                NoticeDebug.showPreviewIfAsked()
                NoticeDebug.probeAccessibilityIfAsked()
            }
        #endif
    }
}
