import Synchronization

/// The listening speed for on-device speech: the facade sets it, the on-device voice reads it
/// for each utterance (the speed is synthesized, not time-stretched; the renderer plays at 1x).
public enum LocalSpeechSpeed {
    public static let current = Mutex<Double>(1)
}
