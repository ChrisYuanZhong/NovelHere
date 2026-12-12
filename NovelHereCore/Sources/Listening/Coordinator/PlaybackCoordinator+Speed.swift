import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

// Whose speed the player shows and sets, and the speeds the voices speak at (requests-6
// decision 49; design-2 §1.1, §1.7, §1.9).
extension PlaybackCoordinator {
    /// Whose speed the player shows and sets (requests-6 decision 49): the voice playing
    /// now, or the current voice while paused. The on-device voice while one of its
    /// sentences plays, while it has taken over, while it was chosen, while no cloud audio
    /// can come, or before the scheduler has named a config; otherwise the config in use
    /// (an item of current audio playing names it when the scheduler has not). A fallback
    /// playing (a download or the Short-term Buffer at its own speed) reports the current
    /// voice; the status line names the fallback's speed.
    var speedVoice: SpeedVoice {
        if let item = playingItem {
            switch item.content {
            case .local: return .onDevice
            case .cloud(let run) where !run.layout.isFallback:
                return .cloud(configID: link.activeConfigID ?? run.layout.configID)
            case .cloud, .titlePause: break
            }
        }
        if isHandedOff || voicePreference == .onDevice { return .onDevice }
        if case .unavailable = link.outlook { return .onDevice }
        return link.activeConfigID.map { .cloud(configID: $0) } ?? .onDevice
    }

    /// The speed the user set for `speedVoice`, within the voice's own range
    /// (`VoiceSpeeds.range(of:)`: 0.5–2, 0.25–4 for an OpenAI-compatible voice).
    var currentRate: Double {
        preferences.speeds.speed(of: speedVoice)
    }

    /// The speed `speedVoice` speaks at: `currentRate` as its voice can make it.
    var currentSpeed: Double {
        speedSupport.speaks(at: currentRate)
    }

    /// What speeds `speedVoice` can make (design-2 §1.1): the on-device voice's, or the
    /// cloud voice's: of the item of current audio playing when it is that config's, else
    /// of the config in use. Always the same config as `currentRate`, whose range differs by
    /// provider: an item of another config still playing out after a failover, or paused on
    /// after a reorder, doesn't lend it its range.
    var speedSupport: SpeedSupport {
        #if DEBUG
        if let speedSupportOverride { return speedSupportOverride }
        #endif
        switch speedVoice {
        case .onDevice:
            return onDeviceSpeedSupport
        case .cloud(let configID):
            if let item = playingItem, case .cloud(let run) = item.content, !run.layout.isFallback,
               run.layout.configID == configID {
                return run.layout.fingerprint.map { .cloudVoice($0) } ?? .cloudVoice(named: run.layout.voiceName)
            }
            if link.activeConfigID == configID, let voice = link.activeVoice { return .cloudVoice(voice) }
            return .adjustable(preferences.speeds.range(of: speedVoice))
        }
    }

    var onDeviceSpeedSupport: SpeedSupport {
        .onDevice(maximumRate: dependencies.localVoices.maximumRate)
    }

    /// The speed the on-device voice renders at: its own speed (requests-6 decision 49), at
    /// most its fastest.
    var localRate: Double {
        onDeviceSpeedSupport.speaks(at: preferences.speeds.onDevice)
    }

    /// The speed of the audio heard now: the item playing was made at it (a cloud piece's
    /// fingerprint, an on-device sentence's render). With nothing playing, the speed the
    /// voice in use would speak at.
    var audibleSpeed: Double {
        if let item = playingItem {
            switch item.content {
            case .cloud(let run): return run.layout.fingerprint == nil ? currentRate : run.layout.speed
            case .local(let local): return local.rate
            case .titlePause: break
            }
        }
        return currentSpeed
    }
}
