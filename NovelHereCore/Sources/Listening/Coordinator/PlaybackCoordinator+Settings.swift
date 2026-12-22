import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// The voice switch and new settings (requests-6 decisions 49-52).
extension PlaybackCoordinator {
    /// A voice switch (requests-6 decision 52, §3.3). Between cloud configs it is decided
    /// when the scheduler names the config it picked under this switch (`noteActiveVoice`,
    /// the first `.link` stamped with the switch's `voiceSwitch`): another voice (by
    /// fingerprint) restarts the sentence playing with it and posts the notice; a config
    /// with the same voice and speed changes nothing heard, so nothing restarts, nothing
    /// is said and nothing is bought again. Paused, the next play compares fingerprints.
    /// The on-device voice chosen or given up is heard at once: playing, the sentence
    /// restarts with it; paused, at the next play.
    func performSetVoicePreference(_ preference: VoicePreference) async {
        guard preference != voicePreference else {
            await sendDemand(force: true)
            await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
            return
        }
        let before = noticeContext()
        let onDeviceChanges = (voicePreference == .onDevice) != (preference == .onDevice)
        voicePreference = preference
        voiceSwitch &+= 1
        if onDeviceChanges {
            pendingVoiceChange = nil
            armTimer()
            stayed.reset(now: now)
            if isPaused { onDeviceChoiceChangedWhilePaused = true }
            await sendDemand(force: true)
            await refreshAudio(chapter: playhead.chapterIndex)
            noticeAfterChange(.voice, before: before)
            await restartAtCurrentSentence(reason: .retune)
        } else {
            pendingVoiceChange = PendingVoiceChange(before: before, fingerprint: link.activeVoice, voiceSwitch: voiceSwitch)
            await sendDemand(force: true)
        }
        await dependencies.scheduler.trigger(.playbackCommand(startsPlayback: false))
    }

    func performApply(_ newPreferences: ListeningPreferences) async {
        let old = preferences
        let before = noticeContext()
        preferences = newPreferences
        if old.boost != newPreferences.boost { await dependencies.renderer.setBoost(newPreferences.boost) }
        if old.playsWithOtherApps, !newPreferences.playsWithOtherApps {
            // Turned off: a book that plays together with another app has the output to itself
            // from now on.
            await endRejoin()
            await claimAudioIfAlone()
        }
        if old.localVoiceID != newPreferences.localVoiceID {
            await dropOnDeviceSentencesAhead()
            refreshExpectedVoice()
        }
        // A new speed is a commit, as from `setRate` (requests-6 decision 50): the voice
        // playing restarts its sentence; another voice's speed reaches the scheduler.
        let current = speedVoice
        let changed = Self.changedVoices(from: old.speeds, to: newPreferences.speeds, including: current)
        if !changed.isEmpty {
            let audible = changed.contains(current) && playsCurrentVoice
                && speedSupport.speaks(at: old.speeds.speed(of: current))
                    != speedSupport.speaks(at: newPreferences.speeds.speed(of: current))
            // A restart has sent the new speeds and read the chapter's audio with them.
            if await !speedsChanged(changed, audible: audible) {
                await sendDemand(force: true)
                await refreshAudio(chapter: playhead.chapterIndex)
            }
            if changed.contains(current) { noticeAfterChange(.speed, before: before) }
        }
        // Play First changed: what is queued is chosen again by the new order.
        if old.playFirstOrder != newPreferences.playFirstOrder {
            await playFirstChanged()
        }
        if old.fallsBackToOnDeviceVoice, !newPreferences.fallsBackToOnDeviceVoice, isHandedOff,
           case .expected = link.outlook {
            // Turned off while the on-device voice stands in: what it queued plays out, then
            // NovelHere waits for the server voice (decision 97).
            isHandedOff = false
            await fillQueue()
            await afterFill()
        }
        if old.localVoiceGrace != newPreferences.localVoiceGrace || old.playStartGrace != newPreferences.playStartGrace
            || old.fallsBackToOnDeviceVoice != newPreferences.fallsBackToOnDeviceVoice,
           waitingSince != nil {
            await evaluateWaiting()
        }
        if old.speaksChapterTitles != newPreferences.speaksChapterTitles
            || old.skipsFrontMatter != newPreferences.skipsFrontMatter {
            await sendDemand(force: true)
        }
        // Count Only Listening Time (decision 119): `apply`'s `refreshOutputs` holds a
        // running minutes timer or counts it on from its time left, so the time is continuous.
    }

    /// The voices whose speed differs between `old` and `new`: every config either names,
    /// the on-device voice, and `current` (a config neither names follows the fallback).
    nonisolated static func changedVoices(from old: VoiceSpeeds, to new: VoiceSpeeds, including current: SpeedVoice) -> [SpeedVoice] {
        guard old != new else { return [] }
        var voices: [SpeedVoice] = Set(old.cloud.keys).union(new.cloud.keys).sorted().map { .cloud(configID: $0) }
        voices.append(.onDevice)
        if !voices.contains(current) { voices.append(current) }
        return voices.filter { old.speed(of: $0) != new.speed(of: $0) }
    }

    /// Another on-device voice was picked: what the old one rendered ahead, is rendering
    /// or queued and has not started is dropped, so the new voice speaks from the next
    /// sentence.
    private func dropOnDeviceSentencesAhead() async {
        speech.discardAhead()
        if let index = queue.firstIndex(where: { !$0.hasStarted && $0.isLocal }) {
            await truncateTail(from: index, resumingAt: resumeCursor(for: queue[index], at: index))
        }
        await fillQueue()
        await afterFill()
    }
}
