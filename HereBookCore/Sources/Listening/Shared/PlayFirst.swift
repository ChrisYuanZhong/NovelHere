import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

// Play First (owner, FINAL v4; C2, C5, C6): which audio plays for a sentence. `PlayFirst`
// itself is in CoreModel (`ListeningDefaults.swift`), where the stored setting can see it.
//
// - Current (default): the current voice and speed, from stored audio of any origin
//   (failover parts of a download included, while their voice is listed at this speed) or
//   live from the cloud. While the cloud can play and nothing lower has taken over, the
//   coordinator waits for it up to the "wait before local voice" grace; after the grace, or
//   at once when the cloud can't play, a download covering the sentence plays (same voice
//   first, then same speed, then newest); then the on-device voice.
// - Downloads: a download covering the sentence plays first, whatever voice or speed made
//   it; then Current with its grace; then the on-device voice.
// - Once a lower source has taken over (a download or the on-device voice played the
//   sentence before), Current gets the place back only when its audio covers the sentence:
//   no second grace wait, however `cloudCanPlay` flips (design-3 §7.3 rule 5).
// - When the on-device voice was chosen, Current is the on-device voice, which can always
//   speak.

extension PlayFirst {
    /// Downloads come before the current voice and speed.
    public var playsDownloadsFirst: Bool { self == .downloads }
}

/// What played the previous sentence, as Play First's no-re-wait rule needs it. The
/// coordinator keeps it with the queue (the source of the last item entered) and passes nil
/// at a fresh start, a seek, or a chapter's first sentence after a jump.
public enum PlayedSource: Sendable, Hashable {
    /// Audio of the current voices and speed.
    case current
    /// A download made with another voice or speed.
    case download
    /// The on-device voice.
    case onDevice

    /// A source below Current had taken over.
    public var isLowerSource: Bool { self != .current }
}

/// A download's audio for one sentence: `ChapterAudio.fallbacks[fallbackIndex]` at
/// `location`.
public struct DownloadPlacement: Sendable, Hashable {
    public var fallbackIndex: Int
    public var location: CoverageMap.Location

    public init(fallbackIndex: Int, location: CoverageMap.Location) {
        self.fallbackIndex = fallbackIndex
        self.location = location
    }
}

/// Where a sentence's audio comes from under Play First.
public enum PlayFirstSource: Sendable {
    /// Audio of a current voice: `.stored` or `.arriving` as `ChapterAudio.source(forSentence:)`
    /// gives it.
    case current(SentenceAudioSource)
    /// A download: play it now.
    case download(DownloadPlacement)
    /// The sentence needs no audio.
    case skipped
    /// The on-device voice speaks it now: no cloud voice will be asked for it, or the
    /// on-device voice was chosen.
    case localOnly
    /// Nothing plays it yet; current audio may still come. The coordinator waits as for
    /// `SentenceAudioSource.missing` (the grace while the outlook is expected, the on-device
    /// voice at once while it is unavailable, or the on-device voice going on during a
    /// hand-off). `afterGrace`: a download that plays instead of the on-device voice when
    /// the grace ends (asking again then gives the same, unless current audio came).
    case missing(afterGrace: DownloadPlacement?)

    /// Whether this starts a grace wait, given what played before: `missing` does, except
    /// while the on-device voice already speaks (`previous == .onDevice`), where the hand-off
    /// goes on and nothing waits again (design-3 §7.3 rule 5). So a stretch a download covers
    /// waits at most once, and the end of a download's range waits once more.
    public func startsGraceWait(after previous: PlayedSource?) -> Bool {
        guard case .missing = self else { return false }
        return previous != .onDevice
    }

    /// The source to record as `previous` once this plays; nil while nothing plays.
    public var played: PlayedSource? {
        switch self {
        case .current: .current
        case .download: .download
        case .localOnly: .onDevice
        case .skipped, .missing: nil
        }
    }
}

/// What decides whether the cloud can play now (FINAL v4: "When the cloud cannot play
/// (offline, out of quota, unreachable, rate-limited past the wait)"). A pure input: the
/// coordinator fills it from `LinkStatus`, the path report, the gate's failed check and the
/// buffer, so this mapping needs no new `LinkStatus` field in stage 1.
public struct CloudPlayability: Sendable, Hashable {
    /// The network path as the path monitor reports it.
    public enum Path: Sendable, Hashable {
        /// No report yet, or a path not proven by a check: counts as able to play while no
        /// check has failed.
        case unproven
        case usable
        /// No path (`.unsatisfied`).
        case offline
        /// Only a satellite path (`NWPath.isUltraConstrained`): HereBook never sends on it
        /// (C15), so the cloud can't play.
        case satelliteOnly
    }

    public var path: Path
    /// Cloud consent was given. Without it the scheduler has no configs.
    public var hasConsent: Bool
    /// A config is usable (enabled, with a key and a v1 shape): `LinkStatus.outlook` is not
    /// `.unavailable(.noConfig)` or `.unavailable(.noUsableConfig)`.
    public var hasUsableConfig: Bool
    /// The audio store can take pieces (`.unavailable(.audioStoreUnavailable)` is false).
    public var storeAvailable: Bool
    /// The state of the config playback buys from (`LinkStatus.state`); nil before the
    /// scheduler has looked.
    public var activeState: LinkState?
    /// A reachability check failed in the current `degraded` stretch.
    public var failedCheckInDegraded: Bool
    /// `rateLimited`: seconds until the next probe may go (`ConfigLinkStatus.retryInSeconds`
    /// of the active config); nil when unknown.
    public var rateLimitRetrySeconds: TimeInterval?
    /// Contiguous audio ahead of the playhead, in listening seconds.
    public var bufferedSeconds: TimeInterval
    /// The state of every config in the user's order (`LinkStatus.configs`).
    public var configStates: [LinkState]

    public init(
        path: Path, hasConsent: Bool, hasUsableConfig: Bool, storeAvailable: Bool = true, activeState: LinkState?,
        failedCheckInDegraded: Bool = false, rateLimitRetrySeconds: TimeInterval? = nil, bufferedSeconds: TimeInterval = 0,
        configStates: [LinkState] = []
    ) {
        self.path = path
        self.hasConsent = hasConsent
        self.hasUsableConfig = hasUsableConfig
        self.storeAvailable = storeAvailable
        self.activeState = activeState
        self.failedCheckInDegraded = failedCheckInDegraded
        self.rateLimitRetrySeconds = rateLimitRetrySeconds
        self.bufferedSeconds = max(bufferedSeconds, 0)
        self.configStates = configStates
    }

    /// From the scheduler's `LinkStatus` and what the coordinator knows besides it.
    public init(
        link: LinkStatus, path: Path, hasConsent: Bool, failedCheckInDegraded: Bool, bufferedSeconds: TimeInterval
    ) {
        var hasUsableConfig = true
        var storeAvailable = true
        if case .unavailable(let reason) = link.outlook {
            switch reason {
            case .noConfig, .noUsableConfig: hasUsableConfig = false
            case .audioStoreUnavailable: storeAvailable = false
            case .onDeviceVoiceChosen: break
            }
        }
        let active = link.activeConfigID.flatMap { id in link.configs.first { $0.configID == id } }
        self.init(
            path: path, hasConsent: hasConsent, hasUsableConfig: hasUsableConfig, storeAvailable: storeAvailable,
            activeState: link.state, failedCheckInDegraded: failedCheckInDegraded,
            rateLimitRetrySeconds: active?.retryInSeconds, bufferedSeconds: bufferedSeconds,
            configStates: link.configs.map(\.state))
    }

    /// States in which a config can't make audio until something outside the network
    /// changes: a quota, its key or its config (and a key that can't be read now, or no
    /// usable config at all).
    public static func isOut(_ state: LinkState) -> Bool {
        switch state {
        case .quotaSuspected, .quotaExhausted, .authFailed, .configError, .secretsUnavailable, .missingKey, .unusable:
            true
        case .healthy, .offline, .degraded, .recovering, .serverTrouble, .rateLimited:
            false
        }
    }

    /// Whether current audio can come from the cloud now.
    /// - False: no consent; no usable config; the store can't take audio; no path; a
    ///   satellite-only path; every config out (quota, auth, config); the active config
    ///   offline, `degraded` after a failed check, `serverTrouble`, rate-limited for longer
    ///   than what is buffered (or for an unknown time), or out.
    /// - True: `healthy`, `recovering`, `degraded` with no failed check, and no state yet on
    ///   a path not proven, with no failed check.
    public var cloudCanPlay: Bool {
        guard hasConsent, hasUsableConfig, storeAvailable else { return false }
        switch path {
        case .offline, .satelliteOnly: return false
        case .unproven, .usable: break
        }
        if !configStates.isEmpty, configStates.allSatisfy(Self.isOut) { return false }
        guard let activeState else { return !failedCheckInDegraded }
        switch activeState {
        case .healthy, .recovering:
            return true
        case .degraded:
            return !failedCheckInDegraded
        case .offline, .serverTrouble:
            return false
        case .rateLimited:
            guard let retry = rateLimitRetrySeconds, retry.isFinite else { return false }
            return retry <= bufferedSeconds
        case .quotaSuspected, .quotaExhausted, .authFailed, .configError, .secretsUnavailable, .missingKey, .unusable:
            return false
        }
    }
}

extension ChapterAudio {
    /// Where sentence `index` is played from under Play First (FINAL v4).
    ///
    /// - `playFirst`: the setting.
    /// - `cloudCanPlay`: `CloudPlayability.cloudCanPlay` now.
    /// - `previous`: what played the sentence before; nil at a fresh start, a seek or a
    ///   chapter's first sentence after a jump.
    /// - `onDeviceVoiceChosen`: the listener chose the on-device voice
    ///   (`VoicePreference.onDevice`): Current is the on-device voice.
    /// - `preferredVoice`: the current voice at the current speed, which downloads are
    ///   ranked against (same voice family first, then same speed, then newest); by default
    ///   the first of `voices`.
    ///
    /// Rules, in order:
    /// 1. Out of range: `missing` with nothing after the grace. Nothing to say: `skipped`.
    /// 2. The on-device voice chosen: a covering download under Downloads, else `localOnly`.
    /// 3. Downloads: a covering download.
    /// 4. Current audio covering the sentence (stored or arriving).
    /// 5. No cloud voice will be asked for it (`localOnly`): a covering download, else
    ///    `localOnly`. Nothing is waited for.
    /// 6. The cloud can't play: a covering download at once, else `missing` (as today).
    /// 7. A lower source had taken over: a covering download at once (no second wait).
    /// 8. Otherwise wait for current audio: `missing`, with the covering download (if any)
    ///    to play when the grace ends.
    public func source(
        forSentence index: Int, playFirst: PlayFirst, cloudCanPlay: Bool, previous: PlayedSource?,
        onDeviceVoiceChosen: Bool = false, preferredVoice: VoiceFingerprint? = nil
    ) -> PlayFirstSource {
        guard sentences.indices.contains(index) else { return .missing(afterGrace: nil) }
        if sentences[index].isSkipped { return .skipped }
        let download = downloadPlacement(
            forSentence: index, preferredVoice: preferredVoice ?? (onDeviceVoiceChosen ? nil : voices.first?.fingerprint))
        if onDeviceVoiceChosen {
            if playFirst == .downloads, let download { return .download(download) }
            return .localOnly
        }
        if playFirst == .downloads, let download { return .download(download) }
        if let current = currentSource(forSentence: index) { return .current(current) }
        if localOnly.contains(where: { $0.contains(index) }) {
            return download.map(PlayFirstSource.download) ?? .localOnly
        }
        if !cloudCanPlay {
            return download.map(PlayFirstSource.download) ?? .missing(afterGrace: nil)
        }
        if previous?.isLowerSource == true, let download { return .download(download) }
        return .missing(afterGrace: download)
    }

    /// The best download covering sentence `index`, ranked against `preferredVoice`: the
    /// same voice family first (`VoiceFingerprint.isSameVoice`), then the same speed (the
    /// same `serverRate`), then the newest; the first listed on a full tie. Nil when no
    /// download covers it.
    public func downloadPlacement(forSentence index: Int, preferredVoice: VoiceFingerprint?) -> DownloadPlacement? {
        guard sentences.indices.contains(index), !sentences[index].isSkipped else { return nil }
        var best: (rank: (Int, Int), madeAt: Date, placement: DownloadPlacement)?
        for (fallbackIndex, fallback) in fallbacks.enumerated() {
            guard let location = fallback.coverage.location(covering: index) else { continue }
            let rank = (
                preferredVoice.map { fallback.fingerprint.isSameVoice(as: $0) } == true ? 0 : 1,
                preferredVoice.map { fallback.fingerprint.serverRate == $0.serverRate } == true ? 0 : 1)
            let placement = DownloadPlacement(fallbackIndex: fallbackIndex, location: location)
            if let current = best {
                if rank < current.rank || (rank == current.rank && fallback.madeAt > current.madeAt) {
                    best = (rank, fallback.madeAt, placement)
                }
            } else {
                best = (rank, fallback.madeAt, placement)
            }
        }
        return best?.placement
    }
}
