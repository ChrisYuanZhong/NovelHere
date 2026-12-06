import Foundation

/// Azure's limit on one request (decision 96): "Maximum audio length produced per request:
/// 10 minutes" (Azure Speech quotas and limits, real-time text to speech). There is no
/// limit in characters. A request is planned to make at most 8 minutes, a fifth less, for
/// voices and passages slower than their measured pace; at 0.5× that is about 1,200
/// Chinese characters, at 1× about 2,400.
public enum AzureRequestLimits {
    public static let maxAudioSeconds: TimeInterval = 600
    public static let plannedAudioSeconds: TimeInterval = 480
}
