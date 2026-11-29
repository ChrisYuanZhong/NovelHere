import AVFAudio
import Foundation
import ListeningContracts

/// What a system voice's identifier says that the voice's properties do not. The only
/// place that reads the shape of an identifier.
///
/// Measured on macOS 27 (docs/spikes/on-device-voice.md): compact and super-compact voices
/// report the same quality, and the Eloquence voices carry no novelty trait. Both kinds
/// are the lowest tier (`LocalVoice.Quality`), and Eloquence is a novelty as well.
enum VoiceIdentifierShape {
    static func isSuperCompact(_ identifier: String) -> Bool {
        identifier.contains(".super-compact.")
    }

    static func isEloquence(_ identifier: String) -> Bool {
        identifier.hasPrefix("com.apple.eloquence.")
    }
}

extension LocalVoice {
    /// A voice as the system lists it, with the tier and the novelty flag of PLAN 6.8.
    init(_ voice: AVSpeechSynthesisVoice) {
        self.init(
            id: voice.identifier, name: voice.name, language: voice.language,
            quality: Quality(voice.quality, identifier: voice.identifier),
            isNovelty: voice.voiceTraits.contains(.isNoveltyVoice) || VoiceIdentifierShape.isEloquence(voice.identifier))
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
