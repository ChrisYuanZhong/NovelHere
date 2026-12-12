import AVFAudio
import Foundation
import ListeningContracts

/// The system's voices as `LocalVoice`s: the tier and the novelty flag of PLAN 6.8, read
/// from the voice's properties and, where they say too little, its identifier
/// (`VoiceIdentifierShape`).
extension LocalVoice {
    /// A voice as the system lists it, with the tier and the novelty flag of PLAN 6.8.
    init(_ voice: AVSpeechSynthesisVoice) {
        self.init(
            id: voice.identifier, name: voice.name, language: voice.language,
            quality: Quality(voice.quality, identifier: voice.identifier),
            isNovelty: Self.isNovelty(identifier: voice.identifier, traits: voice.voiceTraits))
    }

    /// Never chosen automatically (PLAN 6.8): the system's novelty voices, the Eloquence
    /// voices and the old Mac voices.
    static func isNovelty(identifier: String, traits: AVSpeechSynthesisVoice.Traits) -> Bool {
        traits.contains(.isNoveltyVoice) || VoiceIdentifierShape.isEloquence(identifier)
            || VoiceIdentifierShape.isOldMacVoice(identifier)
    }
}

extension LocalVoice.Quality {
    init(_ quality: AVSpeechSynthesisVoiceQuality, identifier: String) {
        if VoiceIdentifierShape.isEloquence(identifier) {
            self = .superCompact
            return
        }
        switch quality {
        case .premium: self = .premium
        case .enhanced: self = .enhanced
        default: self = VoiceIdentifierShape.isSuperCompact(identifier) ? .superCompact : .compact
        }
    }
}
