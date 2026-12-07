import Foundation
import ListeningContracts

/// Which voice a download moves to when its voice can't go on (owner decision 17 and
/// FINAL; design-3 §6.5): the next usable cloud voice in the user's order, at the same
/// speed, that is not on a failed key, can make the speed, was not tried by this download
/// and speaks the book's language (or is multilingual). Pure, over plain descriptors the
/// runner builds from the roster and the cached voice list.
public enum DownloadFailover {
    /// One config as a failover candidate.
    public struct Candidate: Sendable, Hashable {
        public var configID: String
        /// The key's non-secret fingerprint: configs sharing it share the quota.
        public var keyFingerprint: String
        /// The voice's short name, e.g. "zh-CN-YunxiNeural".
        public var voiceName: String
        /// The name shown in the record and the sheet.
        public var displayName: String
        /// A Fixed Speed voice (a `:` in the name): it can make only 1x.
        public var isFixedSpeed: Bool
        /// The speeds the voice makes when it is not Fixed Speed (`CloudVoiceConfig.speedRange`:
        /// 0.5x–2x, 0.25x–4x for an OpenAI-compatible voice).
        public var speedRange: ClosedRange<Double>
        /// The cached voice list names secondary locales for it.
        public var hasSecondaryLocales: Bool
        /// The key has a monthly allowance (F0); false for Standard S0 and for a voice with
        /// the allowance off.
        public var hasMonthlyAllowance: Bool
        /// Its requests are billed: no monthly allowance, on a key (a server that takes no
        /// key has no account to bill).
        public var isBilled: Bool
        /// Enabled, with a key and consent, and not in a quota, key or config state.
        public var isUsable: Bool

        public init(
            configID: String, keyFingerprint: String, voiceName: String, displayName: String? = nil,
            isFixedSpeed: Bool = false, speedRange: ClosedRange<Double> = PlaybackRate.range,
            hasSecondaryLocales: Bool = false, hasMonthlyAllowance: Bool = true, isBilled: Bool = false,
            isUsable: Bool = true
        ) {
            self.configID = configID
            self.keyFingerprint = keyFingerprint
            self.voiceName = voiceName
            self.displayName = displayName ?? voiceName
            self.isFixedSpeed = isFixedSpeed
            self.speedRange = speedRange
            self.hasSecondaryLocales = hasSecondaryLocales
            self.hasMonthlyAllowance = hasMonthlyAllowance
            self.isBilled = isBilled
            self.isUsable = isUsable
        }

        /// The voice's locale: the first two parts of its name ("zh-CN" of
        /// "zh-CN-YunxiNeural"); nil when the name has no such form.
        public var locale: String? {
            let parts = voiceName.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count >= 3, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return "\(parts[0])-\(parts[1])"
        }

        /// Speaks more than its own locale: "Multilingual" in its name, or secondary
        /// locales in the voice list.
        public var isMultilingual: Bool {
            hasSecondaryLocales || voiceName.range(of: "Multilingual", options: .caseInsensitive) != nil
        }

        /// Speaks a book whose language is `bookLanguage` (a BCP 47 tag such as "zh-Hans"):
        /// the primary subtags match, or the voice is multilingual. A book with no language,
        /// and a voice whose name has no locale, pass.
        public func speaks(bookLanguage: String?) -> Bool {
            guard let book = Self.primarySubtag(bookLanguage), let locale, let voice = Self.primarySubtag(locale) else {
                return true
            }
            return isMultilingual || book == voice
        }

        static func primarySubtag(_ tag: String?) -> String? {
            guard let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty,
                  let first = tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first else { return nil }
            return String(first)
        }
    }

    /// The candidates in the user's order (`configs` is that order), passing over:
    /// 1. configs that are not usable now;
    /// 2. configs sharing the key of a failed one (`failedKeys`; for the background busy
    ///    trigger this is the busy key, so only another key qualifies);
    /// 3. voices that can't make the job speed (a Fixed Speed voice makes only 1x; another
    ///    voice its `speedRange`);
    /// 4. configs this download already tried (`tried`, its voices so far);
    /// 5. voices that don't speak the book's language and aren't multilingual.
    /// The first is the one the download moves to; none left means it waits.
    public static func candidates(
        _ configs: [Candidate], jobSpeed: Double, failedKeys: Set<String>, tried: Set<String>, bookLanguage: String?
    ) -> [Candidate] {
        configs.filter { candidate in
            candidate.isUsable
                && !failedKeys.contains(candidate.keyFingerprint)
                && (candidate.isFixedSpeed ? jobSpeed == 1 : candidate.speedRange.contains(jobSpeed))
                && !tried.contains(candidate.configID)
                && candidate.speaks(bookLanguage: bookLanguage)
        }
    }

    /// The first candidate a failover could reach that is billed (`isBilled`): the sheet
    /// warns "…may continue with %@, which is billed" before the download starts.
    public static func firstBilled(in candidates: [Candidate]) -> Candidate? {
        candidates.first(where: \.isBilled)
    }
}
