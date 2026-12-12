import CoreModel
import Foundation
import Listening
import TTSConfig

/// An OpenAI-compatible voice's Advanced page (decision 96): whether the server makes the
/// speed, the request sizes, the server's limits, the wait for an answer and the extra
/// fields. Nothing of Azure's: no pitch, style or tier. A new voice starts at Azure's
/// limits (20 requests a minute, 500,000 characters a month) and at sizes and a wait made
/// for servers that make the whole answer before they send it.
struct OpenAICompatibleOptionValues: Equatable {
    var sendsSpeed = true
    var responseTimeoutSeconds = OpenAICompatibleVoiceConfig.defaultResponseTimeoutSeconds
    var firstRequestSize = FirstRequestSize.defaultCharacters
    var laterRequestSize = OpenAICompatibleVoiceConfig.defaultRequestCharacters
    var requestsPerMinute = ProviderLimitDefaults.requestsPerMinute
    var monthlyAllowance = MonthlyAllowance.characters(ProviderLimitDefaults.monthlyAllowance)
    /// Requests at Once; nil for no cap.
    var requestsAtOnce: Int? = OpenAICompatibleVoiceConfig.defaultRequestsAtOnce
    var extraFields: [String: JSONValue] = [:]

    /// A new voice's options.
    init() {}

    /// A saved voice's options: the config's, and the row's columns as the list shows them.
    init(_ config: OpenAICompatibleVoiceConfig, summary: ConfigSummary) {
        sendsSpeed = config.sendsSpeed
        responseTimeoutSeconds = config.responseTimeoutSeconds
        firstRequestSize = summary.firstRequestSize
        laterRequestSize = summary.requestSize
        requestsPerMinute = summary.requestsPerMinute
        monthlyAllowance = summary.monthlyAllowance.map(MonthlyAllowance.characters) ?? .none
        requestsAtOnce = config.maxRequestsAtOnce
        extraFields = config.extraFields
    }

    /// `config` with these options.
    func applied(to config: OpenAICompatibleVoiceConfig) -> OpenAICompatibleVoiceConfig {
        var config = config
        config.sendsSpeed = sendsSpeed
        if !sendsSpeed { config.serverRate = nil }
        config.responseTimeoutSeconds = responseTimeoutSeconds
        config.maxRequestCharacters = laterRequestSize
        config.maxRequestsAtOnce = requestsAtOnce
        config.extraFields = extraFields.filter { !OpenAICompatibleVoiceConfig.fixedFields.contains($0.key) }
        return config
    }

    /// The first size in use is never above the later one.
    var effectiveFirstRequestSize: Int { min(firstRequestSize, laterRequestSize) }

    /// A Later Requests stepper value on the 50-character grid, with the API's 4,096 at the
    /// top (decision 100): rounded up, so the step down from 4,096 (4,046) is 4,050.
    static func laterRequestSize(snapping value: Int) -> Int {
        let top = OpenAICompatibleVoiceConfig.requestSizeRange.upperBound
        return min(top, (value + RequestSize.step - 1) / RequestSize.step * RequestSize.step)
    }

    /// The choices of Requests at Once; nil is No Limit.
    static let requestsAtOnceChoices: [Int?] = [1, 2, 3, 4, 6, 8, nil]

    /// The extra fields as the editor shows them: pretty JSON, keys sorted; empty for none.
    static func text(of fields: [String: JSONValue]) -> String {
        guard !fields.isEmpty else { return "" }
        return String(decoding: JSONValue.object(fields).serialized(pretty: true), as: UTF8.self)
    }

    /// Why typed extra fields can't be used
    enum ExtraFieldsProblem: Error, Equatable {
        case notJSON
        case notAnObject
        case fixedField(String)
    }

    /// `text` with the curly double quotes the keyboard's Smart Punctuation types (“ ” „ ‟)
    /// made straight ("), the only double quote JSON knows. Each is one character for one,
    /// so the cursor keeps its place.
    static func straightQuotes(_ text: String) -> String {
        guard text.contains(where: curlyDoubleQuotes.contains) else { return text }
        return String(text.map { curlyDoubleQuotes.contains($0) ? "\"" : $0 })
    }

    private static let curlyDoubleQuotes: Set<Character> = ["\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}"]

    /// The typed extra fields: empty text is none; otherwise a JSON object without the
    /// members every request has.
    static func extraFields(from text: String) -> Result<[String: JSONValue], ExtraFieldsProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success([:]) }
        guard let json = try? JSONValue.parse(Data(trimmed.utf8)) else { return .failure(.notJSON) }
        guard let object = json.objectValue else { return .failure(.notAnObject) }
        if let fixed = object.keys.sorted().first(where: OpenAICompatibleVoiceConfig.fixedFields.contains) {
            return .failure(.fixedField(fixed))
        }
        return .success(object)
    }
}
