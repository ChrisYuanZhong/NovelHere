import Foundation
import Listening
import TTSConfig

/// The words of an OpenAI-compatible server's setup and editor (decision 96): its failure
/// messages (none of them names Azure), the server's name, the default voice name and the
/// voices a list starts with.
enum OpenAICompatibleText {
    /// The voices of OpenAI's own speech API: what a server's voice list starts with when
    /// the server doesn't list its own (many servers take these names and map them).
    static let openAIVoices = [
        "alloy", "ash", "ballad", "cedar", "coral", "echo", "fable", "marin", "nova", "onyx", "sage", "shimmer", "verse",
    ]

    static var openAIVoiceChoices: [OpenAICompatibleVoiceConfig.VoiceChoice] {
        openAIVoices.map { name in .init(name: name, display: name.prefix(1).uppercased() + name.dropFirst()) }
    }

    /// "tts.example.com:8000/v1": the server as the screens name it.
    static func serverName(_ baseURL: String) -> String {
        OpenAICompatibleVoiceConfig.serverName(ofBaseURL: baseURL)
    }

    /// Page 3's default name: the voice's name and the model, "Vivian · qwen3-tts-1.7b".
    static func defaultName(voice: String, model: String) -> String {
        model.isEmpty ? voice : AzureSetupText.joined(voice, model)
    }

    /// The models a server lists, text-to-speech models first: names with "tts", then with
    /// "speech" or "voice", then with "audio", then the rest, each group in the server's
    /// order. OpenAI's list has chat and audio-chat models too (gpt-4o-audio-preview), which
    /// its speech endpoint doesn't take.
    static func sortedModels(_ models: [String]) -> [String] {
        func rank(_ id: String) -> Int {
            let lowered = id.lowercased()
            if lowered.contains("tts") { return 0 }
            if lowered.contains("speech") || lowered.contains("voice") { return 1 }
            return lowered.contains("audio") ? 2 : 3
        }
        return models.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// "5 minutes", "30 seconds".
    static func duration(_ seconds: TimeInterval) -> String {
        let measurement = seconds >= 60
            ? Measurement(value: seconds / 60, unit: UnitDuration.minutes)
            : Measurement(value: seconds, unit: UnitDuration.seconds)
        return measurement.formatted(.measurement(width: .wide, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    // MARK: Failures

    /// The message for a call to the server that failed; nil for one with nothing to show
    /// (canceled) or one handled elsewhere (consent).
    static func message(_ failure: CloudCallFailure) -> String? {
        switch failure {
        case .invalidAddress:
            String(localized: "Enter the server's address, such as https://api.example.com/v1.", comment: "OpenAI-compatible setup: the address typed isn't an http or https address. Keep the address as it is.")
        case .notOpenAICompatible:
            String(localized: "This address answered, but not as an OpenAI-compatible server. Check the address; it usually ends in /v1.", comment: "OpenAI-compatible setup: the model list is a web page or not JSON.")
        case .serverWantsKey:
            String(localized: "This server needs an API key.", comment: "OpenAI-compatible setup: 401 or 403 without a key.")
        case .serverKeyRejected:
            String(localized: "The server didn't accept this API key.", comment: "OpenAI-compatible setup: 401 or 403 with the key.")
        case .serverRefused(let status, let message):
            if let message {
                String(localized: "The server refused the request (\(status)): \(message)", comment: "OpenAI-compatible setup: a 4xx answer with the server's own words, e.g. an unknown voice or model.")
            } else {
                String(localized: "The server refused the request (\(status)). Check the model and the voice.", comment: "OpenAI-compatible setup: a 4xx answer without words.")
            }
        case .offline:
            String(localized: "No internet connection.")
        case .cannotReach, .noSuchRegion:
            String(localized: "Couldn't reach the server. Check the address and your connection.", comment: "OpenAI-compatible setup: no answer from the server.")
        case .blockedNetwork:
            String(localized: "Couldn't connect to the server securely, or this network needs you to sign in.", comment: "OpenAI-compatible setup: a TLS failure, a redirect or a portal page.")
        case .keyRejected, .resourceRefused:
            String(localized: "The server didn't accept this API key.", comment: "OpenAI-compatible setup: 401 or 403 with the key.")
        case .busy:
            String(localized: "The server is busy. Try again in a minute.", comment: "OpenAI-compatible setup: 429, or no slot of the server's limits.")
        case .answeringAnotherRequest:
            String(localized: "The server is answering another request. Try again when it's done.", comment: "Play Sample, Refresh or Add Voice's check on a server that answers one request at a time (Requests at Once 1): a piece of a book is in flight there, and no slot came within 5 seconds.")
        case .serverProblem:
            String(localized: "The server had a problem. Try again later.", comment: "OpenAI-compatible setup: 5xx.")
        case .badRequest, .noVoices:
            String(localized: "The server couldn't use this request. Check the model and the voice.", comment: "OpenAI-compatible setup: another failure of the request.")
        case .badAudio:
            String(localized: "The server's answer isn't MP3 audio NovelHere can play.", comment: "OpenAI-compatible setup: a 2xx answer that isn't MP3.")
        case .invalidKey, .missingKey, .keyUnavailable, .spendGuard, .needsConsent, .canceled:
            AzureSetupText.message(failure)
        }
    }

    /// Whether a failure is about the key (shown under the key) or the server.
    static func isAboutTheKey(_ failure: CloudCallFailure) -> Bool {
        switch failure {
        case .serverWantsKey, .serverKeyRejected, .invalidKey, .keyRejected, .resourceRefused: true
        default: false
        }
    }
}
