import Foundation
import Testing
@testable import NovelHere

struct AppLanguageOrderTests {
    @Test func preferredScriptLeadsThePairThenEnglish() {
        let tags = ["en-US", "fr", "zh-Hant", "zh-Hans"]
        #expect(AppLanguageOrder(appLanguage: "zh-TW").sorted(tags) == ["zh-Hant", "zh-Hans", "en-US", "fr"])
        #expect(AppLanguageOrder(appLanguage: "zh-Hans-TW").sorted(tags) == ["zh-Hans", "zh-Hant", "en-US", "fr"])
    }

    @Test func chineseStaysTogetherEvenWhenNeitherScriptIsPreferred() {
        let tags = ["zh_TW", "es", "en", "fr", "zh-CN", "ja"]
        let sorted = AppLanguageOrder(appLanguage: "ja").sorted(tags)
        #expect(sorted.prefix(2) == ["ja", "en"])
        #expect(sorted.firstIndex(of: "zh-CN").map { $0 + 1 } == sorted.firstIndex(of: "zh_TW"))
        let others = sorted.filter { ["es", "fr"].contains($0) }
        let names = others.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
        #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test func missingLanguagesDoNotAddChoices() {
        let order = AppLanguageOrder(appLanguage: "de")
        #expect(order.sorted(["fr", "en"]) == ["en", "fr"])
        #expect(order.sorted(["zh-Hant"]) == ["zh-Hant"])
        #expect(order.sorted([]).isEmpty)
    }
}
