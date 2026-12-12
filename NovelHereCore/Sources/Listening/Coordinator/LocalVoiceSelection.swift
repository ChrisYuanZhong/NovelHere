import Foundation
import ListeningContracts

/// The voices of one language, for the "本地语音" list (PLAN 6.8: grouped by language, the
/// system's names as iOS reports them, no quality badge).
public struct LocalVoiceGroup: Sendable, Equatable, Identifiable {
    /// BCP 47, e.g. "zh-CN".
    public var language: String
    /// Sorted by name as the system reports it.
    public var voices: [LocalVoice]

    public init(language: String, voices: [LocalVoice]) {
        self.language = language
        self.voices = voices
    }

    public var id: String { language }
}

/// Which on-device voice speaks (PLAN 6.8). Pure; called by the coordinator before every
/// hand-off and after a watchdog failure, and by the facade for the settings list.
public enum LocalVoiceSelection {
    /// The language NovelHere is made for: what a book without a usable language tag gets.
    static let fallbackLanguage = "zh-CN"

    /// Every installed voice, grouped by language, groups sorted by language tag.
    public static func groups(_ voices: [LocalVoice]) -> [LocalVoiceGroup] {
        Dictionary(grouping: voices, by: \.language)
            .map { LocalVoiceGroup(language: $0.key, voices: $0.value.sorted(by: byName)) }
            .sorted { $0.language < $1.language }
    }

    /// The voices to try for a book, best first: the user's pick (`pick(_:in:)`, when of the
    /// book's language, whatever its region or kind), then the automatic choice. `excluding`
    /// drops voices that failed the watchdog since the last Play or return to the foreground
    /// (PLAN 6.8: "switches to the next voice if a chosen one produces no audio").
    ///
    /// The automatic choice takes the voices of the book's language that are not
    /// `LocalVoice.isNovelty` (novelty, Eloquence and old Mac voices are chosen only by the
    /// user) and ranks them by tier (Premium -> Enhanced -> compact -> super-compact) and by
    /// region, then by name. The regions, best first:
    /// 1. the book's own: the tag's region; for a tag without one, the region of
    ///    `userLocale` when the user's language is the book's (and its script, when the tag
    ///    names one), else the language's usual region, from the system's likely-subtags
    ///    data (en: US, zh: CN, zh-Hant: TW);
    /// 2. the language's usual region (after Meijia, a zh-TW book gets a Mandarin zh-CN
    ///    voice before a Cantonese zh-HK one);
    /// 3. any other.
    ///
    /// A region the tag names comes before the tier: a zh-TW book is read by Meijia before a
    /// Premium zh-CN voice. A region only inferred (the user's or the language's) breaks ties
    /// within a tier: an installed Premium or Enhanced voice is never passed over for a lower
    /// tier of the user's own region. One exception: Chinese is spoken as Cantonese in Hong
    /// Kong and Macau and as Mandarin elsewhere, two languages rather than two accents, so for
    /// a Chinese tag without a region the voices speaking the book's inferred form come first,
    /// whatever their tier (`RegionPreference.speaksOtherwise`).
    ///
    /// - Parameters:
    ///   - language: `BookMetadata.language` (BCP 47, read as `LanguageTag` reads it); nil,
    ///     or a language no voice speaks, falls back to "zh-CN", the language NovelHere is
    ///     made for.
    ///   - userLocale: the user's locale; the current one unless a test sets it.
    public static func candidates(
        installed: [LocalVoice], preferredID: String?, language: String?, excluding: Set<String> = [],
        userLocale: Locale = .current
    ) -> [LocalVoice] {
        let usable = installed.filter { !excluding.contains($0.id) }
        if let tag = language.map(LanguageTag.init), !tag.primary.isEmpty {
            let found = ranked(usable, for: tag, preferredID: preferredID, userLocale: userLocale)
            if !found.isEmpty { return found }
        }
        return ranked(usable, for: LanguageTag(fallbackLanguage), preferredID: preferredID, userLocale: userLocale)
    }

    /// The installed voice the user's pick names: the one with its identifier, else, when the
    /// system replaced that identifier by another tier of the same voice (super-compact
    /// Samantha became compact after use, `LocalVoiceProvider`), the best tier of that voice
    /// now installed (`VoiceIdentifierShape.sameVoiceKey`). Nil when neither is installed.
    /// The settings list puts its checkmark on this voice.
    public static func pick(_ id: String?, in voices: [LocalVoice]) -> LocalVoice? {
        guard let id else { return nil }
        if let exact = voices.first(where: { $0.id == id }) { return exact }
        guard let key = VoiceIdentifierShape.sameVoiceKey(id) else { return nil }
        return voices.filter { $0.sameVoiceKey == key }.max { $0.quality < $1.quality }
    }

    private static func ranked(
        _ voices: [LocalVoice], for tag: LanguageTag, preferredID: String?, userLocale: Locale
    ) -> [LocalVoice] {
        let family = voices
            .map { (voice: $0, tag: LanguageTag($0.language)) }
            .filter { $0.tag.primary == tag.primary }
        guard !family.isEmpty else { return [] }
        let pick = Self.pick(preferredID, in: family.map(\.voice))
        let regions = RegionPreference(tag, userLocale: userLocale)
        let regionFirst = tag.region != nil
        let automatic = family
            .filter { !$0.voice.isNovelty && $0.voice.id != pick?.id }
            .map { voice, voiceTag in
                let region = regions.rank(of: voiceTag)
                let tier = LocalVoice.Quality.premium.rawValue - voice.quality.rawValue
                let otherForm = regions.speaksOtherwise(voiceTag) ? 1 : 0
                return (voice: voice, rank: regionFirst ? (0, region, tier) : (otherForm, tier, region))
            }
            .sorted { lhs, rhs in
                lhs.rank != rhs.rank ? lhs.rank < rhs.rank : byName(lhs.voice, rhs.voice)
            }
            .map(\.voice)
        return (pick.map { [$0] } ?? []) + automatic
    }

    private static func byName(_ lhs: LocalVoice, _ rhs: LocalVoice) -> Bool {
        (lhs.name, lhs.id) < (rhs.name, rhs.id)
    }
}

/// A BCP 47 tag reduced to what voice choice compares, "_" read as "-": the primary
/// language, canonical and in lower case, and the script (lower case) and region (upper
/// case) when the tag names them. Variant subtags are passed over; a private-use or
/// extension part ends it.
///
/// - The language is the system's canonical code (`Locale.identifier(.bcp47, from:)`):
///   "eng" is "en", "zho", "chi" and "cmn" are "zh", "iw" is "he", "no" is "nb"; an
///   extended-language subtag stands for the language ("zh-yue" is "yue").
/// - Cantonese ("yue") is Chinese of Hong Kong, whatever region the tag names: the system's
///   Cantonese voices are listed as yue-HK (iOS 27; their identifiers, and earlier systems,
///   say zh-HK), and they rank with the other Chinese voices by region, so a Cantonese book
///   gets a Cantonese voice first and a Chinese book a Mandarin one.
private struct LanguageTag {
    let primary: String
    let script: String?
    let region: String?

    init(_ tag: String) {
        let parts = tag.replacingOccurrences(of: "_", with: "-").split(separator: "-")
        var rest = parts.dropFirst()
        var language = parts.first.map(String.init) ?? ""
        if let extended = rest.first, extended.count == 3, extended.allSatisfy(\.isLetter) {
            language = String(extended)
            rest = rest.dropFirst()
        }
        var script: String?
        var region: String?
        for part in rest {
            if part.count == 1 { break }
            if script == nil, region == nil, part.count == 4, part.allSatisfy(\.isLetter) {
                script = part.lowercased()
            } else if region == nil,
                      (part.count == 2 && part.allSatisfy(\.isLetter)) || (part.count == 3 && part.allSatisfy(\.isNumber)) {
                region = part.uppercased()
            }
        }
        let canonical = language.isEmpty ? "" : Locale.identifier(.bcp47, from: language)
        let primary = canonical.split(separator: "-").first.map { $0.lowercased() } ?? ""
        if primary == "yue" {
            self.primary = "zh"
            self.region = "HK"
        } else {
            self.primary = primary
            self.region = region
        }
        self.script = script
    }
}

/// The regions of `LocalVoiceSelection.candidates`, best first.
private struct RegionPreference {
    /// The book's own region.
    let own: String?
    /// The language's usual region.
    let usual: String?
    /// How the book is spoken in its own region, for a language spoken in more than one way
    /// (`spokenForm`).
    private let spoken: String?

    init(_ tag: LanguageTag, userLocale: Locale) {
        usual = Self.likelyRegion(of: tag.primary)
        if let region = tag.region {
            own = region
        } else if let userLanguage = userLocale.language.languageCode?.identifier,
                  LanguageTag(userLanguage).primary == tag.primary,
                  tag.script == nil || userLocale.language.script?.identifier.lowercased() == tag.script,
                  let region = userLocale.region?.identifier {
            own = region.uppercased()
        } else {
            own = Self.likelyRegion(of: [tag.primary, tag.script].compactMap { $0 }.joined(separator: "-"))
        }
        spoken = Self.spokenForm(of: tag.primary, in: own)
    }

    /// Whether the voice speaks the book's language in another form than the book's region
    /// does: a Cantonese voice for a Chinese book of the mainland or Taiwan, a Mandarin voice
    /// for one of Hong Kong.
    func speaksOtherwise(_ voice: LanguageTag) -> Bool {
        guard let spoken else { return false }
        return Self.spokenForm(of: voice.primary, in: voice.region) != spoken
    }

    /// Chinese is spoken as Cantonese in Hong Kong and Macau and as Mandarin elsewhere (the
    /// system's Cantonese voices are of Hong Kong, `LanguageTag`); nil for other languages.
    private static func spokenForm(of language: String, in region: String?) -> String? {
        guard language == "zh" else { return nil }
        return region == "HK" || region == "MO" ? "yue" : "cmn"
    }

    /// 0 for the book's own region, 1 for the language's usual one, 2 for any other.
    func rank(of voice: LanguageTag) -> Int {
        guard let region = voice.region else { return 2 }
        if region == own { return 0 }
        if region == usual { return 1 }
        return 2
    }

    /// The region the system's likely-subtags data gives a language: "en" is en-Latn-US,
    /// "zh" zh-Hans-CN, "zh-Hant" zh-Hant-TW.
    private static func likelyRegion(of language: String) -> String? {
        LanguageTag(Locale.Language(identifier: language).maximalIdentifier).region
    }
}
