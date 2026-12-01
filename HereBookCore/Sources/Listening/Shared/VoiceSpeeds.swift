import Foundation
import ListeningContracts

/// A voice that has a speed of its own (requests-6 decision 49): a cloud voice config, or
/// the on-device voice, which has one speed for every on-device voice.
public enum SpeedVoice: Sendable, Hashable {
    /// The cloud voice config with this id.
    case cloud(configID: String)
    case onDevice
}

/// Every voice's own speed (requests-6 decision 49), each `PlaybackRate.normalized`. The
/// facade builds it from the config rows (`StoredCloudConfig.speed`, nil = 1×) and the
/// on-device speed setting; the coordinator plays and asks for audio with it, and the
/// scheduler asks each config at its own speed (`ListeningDemand.speeds`).
public struct VoiceSpeeds: Sendable, Hashable {
    /// Config id → speed, for the configs that have one.
    public private(set) var cloud: [String: Double]
    /// The speed of every config `cloud` doesn't name: 1× in the app.
    public private(set) var fallback: Double
    /// The on-device voice's speed.
    public private(set) var onDevice: Double

    public init(cloud: [String: Double] = [:], fallback: Double = PlaybackRate.normal, onDevice: Double = PlaybackRate.normal) {
        self.cloud = cloud.mapValues(PlaybackRate.normalized)
        self.fallback = PlaybackRate.normalized(fallback)
        self.onDevice = PlaybackRate.normalized(onDevice)
    }

    /// Every voice at `rate`: what one global speed was before decision 49 (tests, and
    /// `ListeningPreferences(rate:)`).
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

    /// The same table with `voice` at `rate` (normalized).
    public func setting(_ rate: Double, for voice: SpeedVoice) -> VoiceSpeeds {
        var copy = self
        switch voice {
        case .cloud(let id): copy.cloud[id] = PlaybackRate.normalized(rate)
        case .onDevice: copy.onDevice = PlaybackRate.normalized(rate)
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
