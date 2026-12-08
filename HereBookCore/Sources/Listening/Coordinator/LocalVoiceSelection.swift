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
    /// The language HereBook is made for: what a book without a usable language tag gets.
    static let fallbackLanguage = "zh-CN"

    /// Every installed voice, grouped by language, groups sorted by language tag.
    public static func groups(_ voices: [LocalVoice]) -> [LocalVoiceGroup] {
        Dictionary(grouping: voices, by: \.language)
            .map { LocalVoiceGroup(language: $0.key, voices: $0.value.sorted(by: byName)) }
            .sorted { $0.language < $1.language }
    }

    /// The voices to try for a book, best first: the user's pick (when installed and of the
    /// book's language family or chosen regardless), then within the book's language
    /// Premium -> Enhanced -> compact -> super-compact. Novelty and Eloquence voices only
    /// when the user picked one. `excluding` drops voices that failed the watchdog since
    /// the last Play or return to the foreground (PLAN 6.8: "switches to the next voice if
    /// a chosen one produces no audio").
    ///
    /// The book's own tag ranks first; voices of the same language with another region
    /// (zh-TW for a zh-CN book) follow, also by quality. The pick counts when its primary
    /// language is the book's, whatever its region or kind.
    ///
    /// - Parameter language: `BookMetadata.language` (BCP 47); nil or unmatched falls back
    ///   to "zh-CN", the language HereBook is made for.
    public static func candidates(
        installed: [LocalVoice], preferredID: String?, language: String?, excluding: Set<String> = []
    ) -> [LocalVoice] {
        let usable = installed.filter { !excluding.contains($0.id) }
        let tag = language.map(LanguageTag.init).flatMap { $0.primary.isEmpty ? nil : $0 }
        if let tag {
            let found = ranked(usable, for: tag, preferredID: preferredID)
            if !found.isEmpty { return found }
        }
        return ranked(usable, for: LanguageTag(fallbackLanguage), preferredID: preferredID)
    }

    private static func ranked(_ voices: [LocalVoice], for tag: LanguageTag, preferredID: String?) -> [LocalVoice] {
        let family = voices.filter { LanguageTag($0.language).primary == tag.primary }
        let pick = preferredID.flatMap { id in family.first { $0.id == id } }
        let automatic = family
            .filter { !$0.isNovelty && $0.id != pick?.id }
            .sorted { lhs, rhs in
                let lhsExact = LanguageTag(lhs.language) == tag
                let rhsExact = LanguageTag(rhs.language) == tag
                if lhsExact != rhsExact { return lhsExact }
                if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
                return byName(lhs, rhs)
            }
        return (pick.map { [$0] } ?? []) + automatic
    }

    private static func byName(_ lhs: LocalVoice, _ rhs: LocalVoice) -> Bool {
        (lhs.name, lhs.id) < (rhs.name, rhs.id)
    }
}

/// A BCP 47 tag reduced to what voice choice compares: the primary language and the rest,
/// case-folded, "_" read as "-".
private struct LanguageTag: Equatable {
    let primary: String
    let rest: String

    init(_ tag: String) {
        let parts = tag.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-")
        primary = parts.first.map(String.init) ?? ""
        rest = parts.dropFirst().joined(separator: "-")
    }
}
