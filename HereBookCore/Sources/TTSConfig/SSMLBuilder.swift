import CoreModel
import Foundation

/// Builds the SSML document sent to Azure. Only the markup the config asks for is added:
/// everything inside `<voice>` is billed on every request.
public struct SSMLBuilder: Sendable {
    public init() {}

    public func ssml(for text: String, config: AzureVoiceConfig, voiceOverride: String? = nil) -> String {
        let voice = voiceOverride?.trimmed.nonEmpty ?? config.voice
        return Self.document(
            config: config,
            voice: voice,
            content: Self.voiceContent(for: text, config: config, voice: voice)
        )
    }

    /// False when there is no letter or digit to speak (whitespace, punctuation, symbols only).
    /// The same table the text rules use to skip a sentence, so the two cannot disagree.
    public static func hasSpeakableContent(_ text: String) -> Bool {
        SpeakableText.hasSpeakableContent(text)
    }

    /// Text made safe for XML content or a quoted attribute: `& < > " '` become entities;
    /// characters XML 1.0 forbids (U+0000-0008, 000B, 000C, 000E-001F, FFFE, FFFF), the
    /// replacement character left by unpaired surrogates (U+FFFD) and the attachment
    /// placeholder (U+FFFC) are dropped.
    public static func escape(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0xFFFC, 0xFFFD, 0xFFFE, 0xFFFF:
                continue
            case 0x26: out.append(contentsOf: "&amp;".unicodeScalars)
            case 0x3C: out.append(contentsOf: "&lt;".unicodeScalars)
            case 0x3E: out.append(contentsOf: "&gt;".unicodeScalars)
            case 0x22: out.append(contentsOf: "&quot;".unicodeScalars)
            case 0x27: out.append(contentsOf: "&apos;".unicodeScalars)
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    // MARK: Assembly (shared with BillableCounter and the config writer)

    /// What goes between `<voice ...>` and `</voice>`: the escaped text inside the configured
    /// express-as / lang / prosody wrappers. This is the billed part of a request.
    ///
    /// - Parameter voice: the voice the request names, when it is not the config's own
    ///   (`ssml(for:config:voiceOverride:)`); it decides whether prosody may be sent.
    static func voiceContent(for text: String, config: AzureVoiceConfig, voice: String? = nil) -> String {
        let (open, close) = wrappers(for: config, voice: voice)
        return open + escape(text) + close
    }

    /// `express-as > lang > prosody` (design-2 §1.12): SSML lets express-as contain prosody,
    /// not the reverse, and `<lang>` sits between them. Each wrapper is written only when
    /// the config asks for it, because every character of it is billed: prosody at 1× and
    /// with no pitch is left out (31 characters for a rate), and `<lang>` only with a
    /// speaking language (30 characters). A Fixed Speed voice (`supportsProsody` false)
    /// never gets prosody, neither rate nor pitch.
    static func wrappers(for config: AzureVoiceConfig, voice: String? = nil) -> (open: String, close: String) {
        var open = ""
        var close = ""
        if config.style != nil || config.role != nil {
            open += "<mstts:express-as"
            if let style = config.style { open += " style=\"\(escape(style))\"" }
            if config.style != nil, let degree = config.styleDegree { open += " styledegree=\"\(escape(degree))\"" }
            if let role = config.role { open += " role=\"\(escape(role))\"" }
            open += ">"
            close = "</mstts:express-as>"
        }
        if let language = config.speakingLanguage {
            open += "<lang xml:lang=\"\(escape(language))\">"
            close = "</lang>" + close
        }
        let prosody = AzureVoiceConfig.supportsProsody(voice: voice ?? config.voice)
        let pitch = prosody ? config.pitch : nil
        let rate = prosody ? config.serverRate : nil
        if pitch != nil || rate != nil {
            open += "<prosody"
            if let pitch { open += " pitch=\"\(escape(pitch))\"" }
            if let rate { open += " rate=\"\(escape(rate))\"" }
            open += ">"
            close = "</prosody>" + close
        }
        return (open, close)
    }

    /// `content` is inserted as is: escaped text, or a placeholder when writing a template.
    static func document(config: AzureVoiceConfig, voice: String, content: String) -> String {
        var speak = "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\""
        if config.style != nil || config.role != nil {
            speak += " xmlns:mstts=\"\(SSMLTemplate.msttsNamespace)\""
        }
        speak += " xml:lang=\"\(escape(config.effectiveLanguage))\">"
        return speak + "<voice name=\"\(escape(voice))\">" + content + "</voice></speak>"
    }
}
