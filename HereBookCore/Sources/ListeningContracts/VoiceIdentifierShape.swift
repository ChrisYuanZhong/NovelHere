import Foundation

/// What a system voice's identifier says that the voice's properties do not. The only
/// place that reads the shape of an identifier: `Playback` reads the tier and the novelty
/// flag with it, and the coordinator finds a stored pick again with `sameVoiceKey`.
///
/// Measured on macOS 27 (docs/spikes/on-device-voice.md): compact and super-compact voices
/// report the same quality, and neither the Eloquence voices nor the old Mac voices that
/// are not novelties (Fred, Junior, Kathy, Ralph) carry the novelty trait. Super-compact
/// and Eloquence voices are the lowest tier (`LocalVoice.Quality`); Eloquence and the old
/// Mac voices are novelties as well (chosen only by the user).
public enum VoiceIdentifierShape {
    /// The prefix of the system's voices that come in tiers:
    /// "com.apple.voice.<tier>.<language>.<name>".
    static let tieredPrefix = "com.apple.voice."

    public static func isSuperCompact(_ identifier: String) -> Bool {
        identifier.contains(".super-compact.")
    }

    public static func isEloquence(_ identifier: String) -> Bool {
        identifier.hasPrefix("com.apple.eloquence.")
    }

    /// The old Mac voices, "com.apple.speech.synthesis.voice.<name>", which iOS lists as
    /// well: Fred, Junior, Kathy, Ralph and the novelty voices (Albert, Bad News, Zarvox, ...).
    public static func isOldMacVoice(_ identifier: String) -> Bool {
        identifier.hasPrefix("com.apple.speech.synthesis.voice.")
    }

    /// The voice apart from its tier: "<language>.<name>" of
    /// "com.apple.voice.<tier>.<language>.<name>" ("en-GB.Daniel" for both
    /// com.apple.voice.super-compact.en-GB.Daniel and com.apple.voice.compact.en-GB.Daniel);
    /// nil for an identifier of another shape. The system replaces a voice by another tier
    /// of it under a new identifier (`LocalVoiceProvider`); two identifiers with one key are
    /// the same voice.
    public static func sameVoiceKey(_ identifier: String) -> String? {
        guard identifier.hasPrefix(tieredPrefix) else { return nil }
        let rest = identifier.dropFirst(tieredPrefix.count)
        guard let tierEnd = rest.firstIndex(of: ".") else { return nil }
        let key = rest[rest.index(after: tierEnd)...]
        guard let nameStart = key.firstIndex(of: "."), nameStart > key.startIndex, nameStart < key.index(before: key.endIndex)
        else { return nil }
        return String(key)
    }
}

extension LocalVoice {
    /// The voice apart from its tier (`VoiceIdentifierShape.sameVoiceKey`); nil for a voice
    /// whose identifier is of another shape.
    public var sameVoiceKey: String? { VoiceIdentifierShape.sameVoiceKey(id) }
}
