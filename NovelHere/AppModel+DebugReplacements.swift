#if DEBUG
import Foundation
import Listening
import ListeningContracts
import OSLog
import TTSPlanning

// The replacements' harnesses (decision 121): rules added at launch and the contents sheet
// opened on a segment, so the Replacements page, its editor and its guide can be looked at
// in the simulator without tapping through. Debug builds only.
extension DebugLaunch {
    private static let replacementLogger = Logger(subsystem: "com.chriszhong.NovelHere", category: "DebugLaunch")

    /// What `-NHOpenContents` opens: the sheet's segment and, on the replacements, what
    /// their page opens over itself.
    struct ContentsOpening: Equatable {
        var segment: ReaderContentsSheet.Segment
        var replacements: ReplacementList.Opening?
    }

    /// The contents sheet has been opened by `-NHOpenContents` in this process.
    private static var hasOpenedContents = false

    /// `-NHOpenContents`: what to open, the first time it is asked in this process; nil
    /// without the argument, with a value that names nothing, or once asked.
    static func contentsOpening(_ defaults: UserDefaults) -> ContentsOpening? {
        guard !hasOpenedContents, let value = defaults.string(forKey: "NHOpenContents"),
              let opening = contentsOpening(from: value)
        else { return nil }
        hasOpenedContents = true
        return opening
    }

    /// `contents`, `bookmarks`, `search`, `replacements`, or `replacements:` followed by
    /// `new-text`, `new-pronunciation`, `first` or `guide`.
    static func contentsOpening(from value: String) -> ContentsOpening? {
        let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        switch (parts.first.map(String.init), parts.count) {
        case ("contents", 1): return ContentsOpening(segment: .contents)
        case ("bookmarks", 1): return ContentsOpening(segment: .bookmarks)
        case ("search", 1): return ContentsOpening(segment: .search)
        case ("replacements", 1): return ContentsOpening(segment: .replacements)
        case ("replacements", 2):
            guard let opening = ReplacementList.Opening(rawValue: String(parts[1])) else { return nil }
            return ContentsOpening(segment: .replacements, replacements: opening)
        default: return nil
        }
    }

    /// `-NHAddReplacement`'s rules for `bookID`: one per line of `value`, each
    /// `text|pronunciation|regex-text|regex-pronunciation:<find>=<replacement>`. Find is
    /// everything between the first `:` and the LAST `=` of the line, as it is (an
    /// expression may hold `=`, as a lookahead does; a replacement then can't); nothing
    /// after the `=` is a rule that deletes. A line that is not of this form, or whose rule
    /// would not be used (`ReplacementRule.validate`), is left out.
    static func replacements(from value: String, bookID: String) -> [ReplacementRule] {
        value.split(separator: "\n").compactMap { line -> ReplacementRule? in
            guard let colon = line.firstIndex(of: ":"), let equals = line.lastIndex(of: "="), colon < equals else { return nil }
            let scope: ReplacementRule.Scope
            let isRegex: Bool
            switch line[..<colon] {
            case "text": (scope, isRegex) = (.displayAndTTS, false)
            case "pronunciation": (scope, isRegex) = (.ttsOnly, false)
            case "regex-text": (scope, isRegex) = (.displayAndTTS, true)
            case "regex-pronunciation": (scope, isRegex) = (.ttsOnly, true)
            default: return nil
            }
            let rule = ReplacementRule(
                pattern: String(line[line.index(after: colon)..<equals]), replacement: String(line[line.index(after: equals)...]),
                isRegex: isRegex, scope: scope, bookID: bookID)
            return (try? rule.validate()) == nil ? nil : rule
        }
    }

    /// Whether the two rules do the same to the same book, whatever their ids and switches.
    static func isSameReplacement(_ one: ReplacementRule, _ other: ReplacementRule) -> Bool {
        one.pattern == other.pattern && one.replacement == other.replacement && one.isRegex == other.isRegex
            && one.scope == other.scope && one.bookID == other.bookID
    }

    /// Commits `-NHAddReplacement`'s rules for the newest book, as the Replacements page
    /// saves a rule (`commitRuleChange`, keeping the stored audio), each unless the book has
    /// one that does the same already, so a relaunch adds none. Logs counts and failures; no
    /// book text.
    fileprivate static func addReplacements(_ value: String, into services: NovelHereServices) async {
        guard let book = await services.currentBooks()?.first else {
            replacementLogger.error("Add replacement: no book")
            return
        }
        var existing: [ReplacementRule] = []
        for await rules in services.replacementRules(bookID: book.id) {
            existing = rules
            break
        }
        let asked = replacements(from: value, bookID: book.id)
        var added = 0
        for rule in asked where !existing.contains(where: { isSameReplacement($0, rule) }) {
            do throws(RuleChangeFailure) {
                try await services.commitRuleChange(.save(rule))
                existing.append(rule)
                added += 1
            } catch {
                replacementLogger.error("Add replacement failed: \(error.message, privacy: .public)")
            }
        }
        replacementLogger.info("Replacements asked: \(asked.count), added: \(added)")
    }
}

extension AppModel {
    /// `-NHAddReplacement`, after `-NHOpenFirstBook`: at once, or `-NHAddReplacementAfter`
    /// seconds from now in a task of its own (the automation goes on), so the open reader
    /// can be watched taking the new text.
    func addDebugReplacementsIfAsked(_ services: NovelHereServices) async {
        guard let value = defaults.string(forKey: "NHAddReplacement"), !value.isEmpty else { return }
        if let seconds = defaults.string(forKey: "NHAddReplacementAfter").flatMap(Double.init), seconds > 0 {
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                await DebugLaunch.addReplacements(value, into: services)
            }
        } else {
            await DebugLaunch.addReplacements(value, into: services)
        }
    }
}
#endif
