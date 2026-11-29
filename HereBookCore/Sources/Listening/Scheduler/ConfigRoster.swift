import CoreModel
import Foundation
import ListeningShared
import TTSConfig
import TTSControl

/// The configs in the user's order, sorted into those the gate is told about (a voice v1
/// can use, a stored key, enabled) and those it never sees. Pure; `SynthesisScheduler`
/// keeps one and replaces it on every `setConfigs`.
struct ConfigRoster: Sendable {
    /// A config the gate knows: one that can send.
    struct Usable: Sendable, Equatable {
        let config: SchedulerConfig
        let azure: AzureVoiceConfig
        let keyFingerprint: String

        var id: String { config.id }
        var fingerprint: VoiceFingerprint { azure.fingerprint }
        var host: HostKey { HostKey(azure.host) }
    }

    private(set) var all: [SchedulerConfig] = []
    private(set) var usable: [Usable] = []

    init(_ configs: [SchedulerConfig] = []) {
        all = configs
        usable = configs.compactMap { config in
            guard config.isEnabled, let azure = config.azure, let key = config.keyFingerprint else { return nil }
            return Usable(config: config, azure: azure, keyFingerprint: key)
        }
    }

    func usable(_ id: String) -> Usable? {
        usable.first { $0.id == id }
    }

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
