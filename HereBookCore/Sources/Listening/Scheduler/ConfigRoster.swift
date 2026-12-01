import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSConfig
import TTSControl

/// The configs in the user's order, sorted into those the gate is told about (a voice v1
/// can use, a stored key, enabled) and those it never sees. Pure; `SynthesisScheduler`
/// keeps one and replaces it on every `setConfigs` and on every change of the demand's
/// speeds.
///
/// **The speed is a synthesis setting** (design-2 §1.3), **per voice** (requests-6 decision
/// 49). Each usable Azure config is asked at its own speed (`speeds`, else
/// `synthesisRate`): its `serverRate` is `PlaybackRate.ssmlRate` of that speed for a voice
/// that `supportsProsody`, and nil for a Fixed Speed voice (which speaks at 1×). A
/// `serverRate` in a pushed config (an imported template, or the speed an older facade
/// pushed) is replaced. Two configs with one voice and one speed have one fingerprint and
/// share their audio (decision 52); at different speeds they are different voices for
/// playback. Only the active config's voice is Current everywhere
/// (`ChapterView`), so another config's speed never plays in its place.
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
    /// The speed of every config `speeds` doesn't name, `PlaybackRate.normalized`.
    private(set) var synthesisRate: Double = PlaybackRate.normal
    /// Each config's own speed by id, `PlaybackRate.normalized` (requests-6 decision 49).
    private(set) var speeds: [String: Double] = [:]

    init(_ configs: [SchedulerConfig] = [], synthesisRate: Double = PlaybackRate.normal, speeds: [String: Double] = [:]) {
        let rate = PlaybackRate.normalized(synthesisRate)
        let own = speeds.mapValues(PlaybackRate.normalized)
        all = configs
        self.synthesisRate = rate
        self.speeds = own
        usable = configs.compactMap { config in
            guard config.isEnabled, let azure = config.azure, let key = config.keyFingerprint else { return nil }
            return Usable(config: config, azure: Self.voice(azure, at: own[config.id] ?? rate), keyFingerprint: key)
        }
    }

    /// The same configs asked at another speed, each (`speeds` names none).
    func at(rate: Double) -> ConfigRoster {
        ConfigRoster(all, synthesisRate: rate)
    }

    /// The same configs asked at these speeds.
    func at(rate: Double, speeds: [String: Double]) -> ConfigRoster {
        ConfigRoster(all, synthesisRate: rate, speeds: speeds)
    }

    /// The speed config `id` is asked at.
    func speed(of id: String) -> Double {
        speeds[id] ?? synthesisRate
    }

    /// Whether the roster asks at these speeds already.
    func asks(at rate: Double, speeds other: [String: Double]) -> Bool {
        PlaybackRate.normalized(rate) == synthesisRate && other.mapValues(PlaybackRate.normalized) == speeds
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

    /// The fingerprints the usable configs are asked for now, each at its own speed: what
    /// counts as current for the flights' class slots and retention (design-2 §1.5, §1.8;
    /// more generous than playback, where only the active config's voice is Current
    /// everywhere).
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
    /// (fingerprint, speed included) once under the first config that has it. The first is
    /// Current; the others only where a range is handed on to them (`ChapterView`).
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
