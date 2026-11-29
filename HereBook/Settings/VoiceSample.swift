import Foundation

/// What a voice says when it is previewed in 本地语音 (PLAN 6.8): a short sentence in the
/// voice's own language. These are spoken samples, not interface text, so they are written
/// in their language and not localised. A language without a sentence here says its own
/// name in its own language, which the system knows for every language it has voices for.
enum VoiceSample {
    static func text(for language: String) -> String {
        let tag = Locale.Language(identifier: language)
        switch tag.languageCode?.identifier {
        case "zh":
            return usesTraditionalScript(tag) ? "你好，這是本機語音的試聽。" : "你好，这是本机语音的试听。"
        case "en": return "Hello, this is a preview of this voice."
        case "ja": return "こんにちは。この声の試聴です。"
        case "ko": return "안녕하세요. 이 목소리의 미리 듣기입니다."
        case "fr": return "Bonjour, voici un aperçu de cette voix."
        case "de": return "Hallo, das ist eine Hörprobe dieser Stimme."
        case "es": return "Hola, esta es una muestra de esta voz."
        case "it": return "Ciao, questo è un ascolto di prova di questa voce."
        case "pt": return "Olá, esta é uma amostra desta voz."
        case "ru": return "Здравствуйте, это образец этого голоса."
        default:
            return Locale(identifier: language).localizedString(forIdentifier: language) ?? language
        }
    }

    /// zh-TW, zh-HK and zh-MO voices read Traditional characters; zh-CN Simplified.
    private static func usesTraditionalScript(_ tag: Locale.Language) -> Bool {
        if let script = tag.script { return script == .hanTraditional }
        return ["TW", "HK", "MO"].contains(tag.region?.identifier ?? "")
    }
}
