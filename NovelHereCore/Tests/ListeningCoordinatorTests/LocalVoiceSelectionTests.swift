import Foundation
import ListeningContracts
import Testing
@testable import ListeningCoordinator

/// PLAN 6.8: the automatic choice within the book's language, the user's pick first,
/// novelty and Eloquence voices only when picked.
@Suite struct LocalVoiceSelectionTests {
    static let premium = LocalVoice(id: "zh.premium", name: "Yu-shu (Premium)", language: "zh-CN", quality: .premium)
    static let enhanced = LocalVoice(id: "zh.enhanced", name: "Li-mu (Enhanced)", language: "zh-CN", quality: .enhanced)
    static let compact = LocalVoice(id: "zh.compact", name: "Tingting", language: "zh-CN", quality: .compact)
    static let superCompact = LocalVoice(id: "zh.super-compact", name: "Tingting", language: "zh-CN", quality: .superCompact)
    static let taiwan = LocalVoice(id: "tw.premium", name: "Meijia", language: "zh-TW", quality: .premium)
    static let novelty = LocalVoice(id: "zh.novelty", name: "Bells", language: "zh-CN", quality: .compact, isNovelty: true)
    static let english = LocalVoice(id: "en.enhanced", name: "Samantha", language: "en-US", quality: .enhanced)

    static let all = [superCompact, english, novelty, compact, taiwan, enhanced, premium]

    @Test func theBetterTierComesFirstWithinTheBooksLanguage() {
        let ranked = LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: "zh-CN")
        #expect(ranked.map(\.id) == ["zh.premium", "zh.enhanced", "zh.compact", "zh.super-compact", "tw.premium"])
    }

    @Test func theUsersPickComesFirstAndMayBeANovelty() {
        let ranked = LocalVoiceSelection.candidates(installed: Self.all, preferredID: "zh.novelty", language: "zh-CN")
        #expect(ranked.first?.id == "zh.novelty")
        #expect(ranked.filter { $0.id == "zh.novelty" }.count == 1)
        let compact = LocalVoiceSelection.candidates(installed: Self.all, preferredID: "zh.compact", language: "zh-CN")
        #expect(compact.map(\.id).prefix(2) == ["zh.compact", "zh.premium"])
    }

    @Test func noveltiesAreNeverChosenAutomatically() {
        let ranked = LocalVoiceSelection.candidates(installed: [Self.novelty], preferredID: nil, language: "zh-CN")
        #expect(ranked.isEmpty)
    }

    @Test func aPickOfAnotherLanguageOrOneNotInstalledIsPassedOver() {
        let other = LocalVoiceSelection.candidates(installed: Self.all, preferredID: "en.enhanced", language: "zh-CN")
        #expect(other.first?.id == "zh.premium")
        #expect(!other.contains { $0.id == "en.enhanced" })
        let gone = LocalVoiceSelection.candidates(installed: Self.all, preferredID: "zh.removed", language: "zh-CN")
        #expect(gone.first?.id == "zh.premium")
    }

    @Test func voicesThatFailedAreExcluded() {
        let ranked = LocalVoiceSelection.candidates(
            installed: Self.all, preferredID: "zh.premium", language: "zh-CN", excluding: ["zh.premium", "zh.enhanced"])
        #expect(ranked.first?.id == "zh.compact")
    }

    @Test func noLanguageOrAnUnmatchedOneMeansChinese() {
        #expect(LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: nil).first?.id == "zh.premium")
        #expect(LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: "fr-FR").first?.id == "zh.premium")
        #expect(LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: "en_us").map(\.id) == ["en.enhanced"])
    }

    @Test func aTagWithoutARegionOrAnEmptyOneIsReadAsTheirLanguageOrChinese() {
        #expect(LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: "").first?.id == "zh.premium")
        #expect(LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: "und").first?.id == "zh.premium")
        // A region in another case or written with "_", or after a script, is still the region.
        let hansCN = LocalVoiceSelection.candidates(installed: Self.all, preferredID: nil, language: "zh_hans_cn")
        #expect(hansCN.map(\.id) == ["zh.premium", "zh.enhanced", "zh.compact", "zh.super-compact", "tw.premium"])
    }

    @Test func voicesAreGroupedByLanguageAndSortedByName() {
        let groups = LocalVoiceSelection.groups(Self.all)
        #expect(groups.map(\.language) == ["en-US", "zh-CN", "zh-TW"])
        #expect(groups[1].voices.map(\.name) == ["Bells", "Li-mu (Enhanced)", "Tingting", "Tingting", "Yu-shu (Premium)"])
        #expect(groups[1].id == "zh-CN")
    }
}
