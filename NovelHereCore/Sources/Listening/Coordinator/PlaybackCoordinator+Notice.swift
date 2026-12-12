import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Play First's status line and the notice after a change (requests-6 decision 51; design-3
// §7.4, §8.9; C7).
extension PlaybackCoordinator {
    /// The status line's source: the item playing is a fallback's audio (a download or the
    /// Short-term Buffer) whose voice and speed are not the current voice's (a download of
    /// the current settings is current audio and shows nothing).
    var playingSource: PlayingSource? {
        guard let item = playingItem, case .cloud(let run) = item.content,
              let label = run.layout.fallback else { return nil }
        let current = book?.audio[run.chapterIndex]?.currentFingerprint
        if let fingerprint = run.layout.fingerprint, fingerprint == current { return nil }
        return PlayingSource(label)
    }

    /// What a notice compares with: the settings before a change, read before it is made.
    struct NoticeContext {
        /// The current voice's fingerprint of the playhead's chapter (the old settings), as a
        /// set (empty while the on-device voice was chosen).
        var fingerprints: Set<VoiceFingerprint>
        /// The config of the cloud item playing, if any.
        var playingConfigID: String?
    }

    func noticeContext() -> NoticeContext? {
        guard let audio = book?.audio[playhead.chapterIndex] else { return nil }
        return NoticeContext(
            fingerprints: Set(audio.voices.prefix(1).map(\.fingerprint)),
            playingConfigID: playingItem?.cloudRun?.layout.configID)
    }

    /// Publishes the notice after a voice or speed change when the next sentences will not
    /// use the new setting (`SourceNotice.after`). Not in the background: the app is not in
    /// front (Siri), and the status line covers it. Lock-screen speed changes never get one
    /// (they do not come through here).
    func noticeAfterChange(_ change: SourceNotice.Change, before: NoticeContext?) {
        guard !isInBackground, let before, book != nil, let audio = book?.audio[playhead.chapterIndex] else { return }
        let playing = lifecycle.phase == .playing
        var index = playing ? max(unitLastSentence, playhead.sentenceIndex) + 1 : playhead.sentenceIndex
        var next: [SourceNotice.Sentence] = []
        while next.count < SourceNotice.lookahead, audio.sentences.indices.contains(index) {
            defer { index += 1 }
            guard !audio.sentences[index].isSkipped else { continue }
            next.append(noticeSentence(index, in: audio, change: change, before: before))
        }
        guard let found = SourceNotice.after(
            change: change, order: preferences.playFirstOrder, cloudCanPlay: cloudCanPlay, nextSentences: next,
            cannotPlayReason: cannotPlayReason, id: lastNoticeID &+ 1) else { return }
        // With the on-device voice chosen no download below Current plays, online or offline.
        if case .downloadBypassed = found.kind, voicePreference == .onDevice { return }
        lastNoticeID = found.id
        notice = found
        expiredNoticeID = nil
        noticeDeadline = now + SourceNotice.displaySeconds
        armTimer()
    }

    private func noticeSentence(
        _ index: Int, in audio: ChapterAudio, change: SourceNotice.Change, before: NoticeContext
    ) -> SourceNotice.Sentence {
        // The fallback that would play it: the first source other than Current in the order
        // that covers it.
        let current = audio.currentFingerprint
        let placement = preferences.playFirstOrder.sources.lazy.filter { $0 != .current }.compactMap {
            audio.fallbackPlacement(forSentence: index, preferredVoice: current, source: $0)
        }.first
        let fallback = placement.map { audio.fallbacks[$0.fallbackIndex] }
        var matchesNew = false
        if let fallback, let current {
            switch change {
            case .speed:
                // The chapter's audio may not show the new speed yet: the speed decides.
                let speaks = SpeedSupport.cloudVoice(current).speaks(at: preferences.speeds.speed(of: speedVoice))
                matchesNew = fallback.fingerprint.isSameVoice(as: current) && abs(fallback.speed - speaks) < 0.001
            case .voice:
                matchesNew = fallback.fingerprint == current
            }
        }
        let previous = audio.fallbacks.first { fallback in
            fallback.downloadID != nil && before.fingerprints.contains(fallback.fingerprint)
                && fallback.coverage.location(covering: index) != nil
        }
        return SourceNotice.Sentence(
            fallback: fallback.map(Self.label), fallbackMatchesNewSettings: matchesNew,
            previousSettingsDownload: previous.map(Self.label))
    }

    static func label(_ fallback: SourcedCoverage) -> FallbackAudioLabel {
        FallbackAudioLabel(origin: fallback.origin, voiceName: fallback.voiceName, speed: fallback.speed)
    }

    /// Why the cloud can't play, as a notice says it: no path (or only a satellite one),
    /// else every config out of quota; nil for other reasons.
    var cannotPlayReason: SourceNotice.CannotPlayReason? {
        switch link.path {
        case .offline, .satelliteOnly: return .offline
        case .unproven, .usable: break
        }
        let states = link.configs.map(\.state)
        if !states.isEmpty, states.allSatisfy({ $0 == .quotaSuspected || $0 == .quotaExhausted }) { return .outOfQuota }
        return nil
    }

    /// The new settings are heard: an item of current audio (or the on-device voice) starts,
    /// so the notice goes at once, and one whose time ran out is no longer true.
    func clearNoticeIfNewSettingsHeard(_ item: QueuedItem) {
        guard notice != nil || expiredNoticeID != nil, pendingVoiceChange == nil else { return }
        if case .cloud(let run) = item.content, run.layout.isFallback { return }
        if case .titlePause = item.content { return }
        clearNotice()
    }

    /// The notice's `SourceNotice.displaySeconds` are up: it leaves the snapshot, which
    /// names it in `expiredNoticeID` until what it says ends (the new settings heard, a stop,
    /// another book or a new notice), so the app can keep it up under VoiceOver or Switch
    /// Control (WCAG 2.2.1).
    func expireNotice() {
        let id = notice?.id
        clearNotice()
        expiredNoticeID = id
    }

    func clearNotice() {
        notice = nil
        noticeDeadline = nil
        expiredNoticeID = nil
        armTimer()
    }

}
