import Foundation

/// Why a stored config cannot be used by the native Azure provider (`StoredConfigReader`).
/// Only configs earlier builds imported from user-exported files can be such a config; it
/// is listed ("暂不支持", PLAN 5.2) with Remove. The app localizes these; associated strings
/// are diagnostics, not UI text.
public enum UnsupportedReason: Error, Equatable, Sendable, Codable {
    /// `_ClassName` is not "JxdAdvCustomTTS": probably not a TTS-source file at all.
    case wrongClassName
    /// A required field is missing or has the wrong shape.
    case malformed(String)
    /// More than one request step in `ttsHandles`.
    case multipleSteps
    case loginRequired
    case webView
    /// http://, ws://, wss:// or any scheme other than https.
    case nonHTTPS
    case notAzureHost
    /// An Azure speech host, but not plain `/cognitiveservices/v1` (other path, port or query).
    case notAzureEndpoint
    case notPOST
    /// `parser.playData` is not "ResponseData": the response is not the audio itself.
    case parserNotDirectAudio
    case unrecognizedDynScript
    /// The request body is not an SSML document.
    case notSSML
    /// SSML, but not one `<voice>` around one text slot with only express-as / prosody
    /// (pitch, rate) wrappers; sending it natively would silently change it.
    case unsupportedSSML(String)
    /// A `%@name&` placeholder other than content and voiceName.
    case unknownPlaceholder(String)
    case noTextPlaceholder
    /// An Azure voice whose output format is not a mono MP3 one: it cannot be played while
    /// it arrives (PLAN 5.3). Decided where the voice is mapped (`StoredConfigShape`), not
    /// by `StoredConfigReader`.
    case outputFormatNotMP3
}
