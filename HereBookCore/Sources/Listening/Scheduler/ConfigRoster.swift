import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl

/// The configs in the user's order, sorted into those the gate is told about (a voice v1
/// can use, a stored key, enabled) and those it never sees. Pure; `SynthesisScheduler`
/// keeps one and replaces it on every `setConfigs` and on every change of the demand's
/// speed.
///
/// **The speed is a synthesis setting** (design-2 §1.3). Every usable Azure config is
/// asked at `synthesisRate`: its `serverRate` is `PlaybackRate.ssmlRate` of that speed for
/// a voice that `supportsProsody`, and nil for a Fixed Speed voice (which speaks at 1×).
/// A `serverRate` in a pushed config (an imported template, or the speed an older facade
/// pushed) is replaced. It has to be every config, not only the first:
/// `ChapterView.excluded(forVoiceAt:)` leaves out what the other listed voices have
/// stored, so a mix of speeds would play old-speed audio and never buy it again.
struct ConfigRoster: Sendable {
    /// A config the gate knows: one that can send.
    struct Usable: Sendable, Equatable {
        /// The config as pushed (its `azure.serverRate` is not what is sent).
        let config: SchedulerConfig
        /// What is sent: the pushed voice at the roster's speed.
        let azure: AzureVoiceConfig
        let keyFingerprint: String

        var id: String { config.id }
        var fingerprint: VoiceFingerprint { azure.fingerprint }
        var host: HostKey { HostKey(azure.host) }

        /// A download's voice on this config (design-3 §6.1): the config's key, host,
        /// health, limiter, ledger and live request size, with every audio-affecting field
        /// replaced by the frozen copy (`DownloadVoice.synthesis`), whose `serverRate` was set
        /// for the job speed. The roster's speed is not applied: it follows playback. Nil
        /// when the frozen settings can't be read.
        func withFrozenVoice(_ synthesis: String) -> Usable? {
            guard let frozen = try? JSONDecoder().decode(AzureVoiceConfig.self, from: Data(synthesis.utf8)) else {
                return nil
            }
            return withFrozenVoice(frozen)
        }

        /// `withFrozenVoice(_:)` with the settings already read. Region and host stay the
        /// config's: they can't be edited, so the frozen voice is valid for its key.
        func withFrozenVoice(_ frozen: AzureVoiceConfig) -> Usable {
            var voice = frozen
            voice.host = azure.host
            voice.region = azure.region
            voice.userAgent = azure.userAgent
            return Usable(config: config, azure: voice, keyFingerprint: keyFingerprint)
        }
    }

    private(set) var all: [SchedulerConfig] = []
    private(set) var usable: [Usable] = []
    /// The speed every usable config is asked at, `PlaybackRate.normalized`.
    private(set) var synthesisRate: Double = PlaybackRate.normal

    init(_ configs: [SchedulerConfig] = [], synthesisRate: Double = PlaybackRate.normal) {
        let rate = PlaybackRate.normalized(synthesisRate)
        all = configs
        self.synthesisRate = rate
        usable = configs.compactMap { config in
            guard config.isEnabled, let azure = config.azure, let key = config.keyFingerprint else { return nil }
            return Usable(config: config, azure: Self.voice(azure, at: rate), keyFingerprint: key)
        }
    }

    /// The same configs asked at another speed.
    func at(rate: Double) -> ConfigRoster {
        ConfigRoster(all, synthesisRate: rate)
    }

    /// `azure` as it is sent at `rate`: the speed's multiplier for a voice that takes
    /// prosody, nothing for a Fixed Speed voice or at 1×.
    static func voice(_ azure: AzureVoiceConfig, at rate: Double) -> AzureVoiceConfig {
        var voice = azure
        voice.serverRate = azure.supportsProsody ? PlaybackRate.ssmlRate(rate) : nil
        return voice
    }

    func usable(_ id: String) -> Usable? {
        usable.first { $0.id == id }
    }

    /// The fingerprints the usable configs are asked for now: what counts as current for
    /// coverage, the flights' class slots and retention (design-2 §1.5, §1.8).
    var fingerprints: Set<VoiceFingerprint> { Set(usable.map(\.fingerprint)) }

    /// Why a config the gate never sees is out: `.unusable` for a shape v1 cannot use or a
    /// disabled config, `.missingKey` for one without a stored key. Nil for a usable one.
    static func standingState(of config: SchedulerConfig) -> LinkState? {
        if config.azure == nil || !config.isEnabled { return .unusable }
        if config.keyFingerprint == nil { return .missingKey }
        return nil
    }

    /// The voices playback may use, preferred first (`ChapterAudio.voices`): the active
    /// config's, then those of the other usable configs in the user's order, each voice
    /// once under the first config that has it.
    func voiceOrder(active: String?) -> [Usable] {
        var seen: Set<VoiceFingerprint> = []
        let first = active.flatMap(usable).map { [$0] } ?? []
        return (first + usable).filter { seen.insert($0.fingerprint).inserted }
    }

    /// The next usable config below `current` in the user's order (PLAN 8 "next cloud
    /// voice"), passing over `excluded`; nil when there is none.
    func next(below current: String, excluding excluded: Set<String>) -> Usable? {
        guard let index = usable.firstIndex(where: { $0.id == current }) else { return nil }
        return usable[(index + 1)...].first { !excluded.contains($0.id) }
    }
}
