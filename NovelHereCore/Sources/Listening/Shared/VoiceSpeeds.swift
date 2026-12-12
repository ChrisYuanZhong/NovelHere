import Foundation
import ListeningContracts

/// A voice that has a speed of its own (requests-6 decision 49): a cloud voice config, or
/// the on-device voice, which has one speed for every on-device voice.
public enum SpeedVoice: Sendable, Hashable {
    /// The cloud voice config with this id.
    case cloud(configID: String)
    case onDevice
}

/// Every voice's own speed (requests-6 decision 49), on the 0.05 grid within that voice's
/// range (`range(of:)`). The facade builds it from the config rows (`StoredCloudConfig.speed`,
/// nil = 1×), each config's range and the on-device speed setting; the coordinator plays
/// and asks for audio with it, and the scheduler asks each config at its own speed
/// (`ListeningDemand.speeds`).
public struct VoiceSpeeds: Sendable, Hashable {
    /// Config id → speed, for the configs that have one.
    public private(set) var cloud: [String: Double]
    /// The speed of every config `cloud` doesn't name: 1× in the app.
    public private(set) var fallback: Double
    /// The on-device voice's speed.
    public private(set) var onDevice: Double
    /// Config id → the speeds its voice makes (`CloudVoiceConfig.speedRange`); a config it
    /// doesn't name makes `PlaybackRate.range`.
    public private(set) var ranges: [String: ClosedRange<Double>]

    /// Each speed `PlaybackRate.normalized` within its voice's range (`range(of:)`).
    public init(
        cloud: [String: Double] = [:], fallback: Double = PlaybackRate.normal, onDevice: Double = PlaybackRate.normal,
        ranges: [String: ClosedRange<Double>] = [:]
    ) {
        self.ranges = ranges
        self.cloud = [:]
        self.fallback = PlaybackRate.normalized(fallback, in: PlaybackRate.range)
        self.onDevice = PlaybackRate.normalized(onDevice, in: PlaybackRate.range)
        for (id, speed) in cloud {
            self.cloud[id] = PlaybackRate.normalized(speed, in: range(of: .cloud(configID: id)))
        }
    }

    /// Every voice at `rate`: what one global speed was before decision 49 (tests).
    public static func all(_ rate: Double) -> VoiceSpeeds {
        VoiceSpeeds(fallback: rate, onDevice: rate)
    }

    /// The speed of `voice`.
    public func speed(of voice: SpeedVoice) -> Double {
        switch voice {
        case .cloud(let id): cloud[id] ?? fallback
        case .onDevice: onDevice
        }
    }

    /// The speed of a cloud config.
    public func speed(ofConfig id: String) -> Double {
        cloud[id] ?? fallback
    }

    /// The speeds `voice` makes: a config's range (`ranges`, `PlaybackRate.range` when it
    /// has none), `PlaybackRate.range` for the on-device voice.
    public func range(of voice: SpeedVoice) -> ClosedRange<Double> {
        switch voice {
        case .cloud(let id): ranges[id] ?? PlaybackRate.range
        case .onDevice: PlaybackRate.range
        }
    }

    /// The same table with `voice` at `rate` (normalized, within the voice's range).
    public func setting(_ rate: Double, for voice: SpeedVoice) -> VoiceSpeeds {
        var copy = self
        let speed = PlaybackRate.normalized(rate, in: range(of: voice))
        switch voice {
        case .cloud(let id): copy.cloud[id] = speed
        case .onDevice: copy.onDevice = speed
        }
        return copy
    }

    /// The entries of `self` that differ from `other`: what a newer table changed.
    public func changes(from other: VoiceSpeeds) -> [(voice: SpeedVoice, speed: Double)] {
        var result: [(SpeedVoice, Double)] = []
        for (id, speed) in cloud.sorted(by: { $0.key < $1.key }) where other.speed(ofConfig: id) != speed {
            result.append((.cloud(configID: id), speed))
        }
        if onDevice != other.onDevice { result.append((.onDevice, onDevice)) }
        return result
    }
}
