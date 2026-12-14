import Foundation
import ListeningContracts
import Testing
@testable import ListeningCoordinator

/// PLAN 6.8 against the voices the iOS 27 simulator lists for English and Chinese
/// (identifier shapes in docs/spikes/on-device-voice.md), flagged as `Playback` flags them:
/// super-compact and Eloquence voices are the lowest tier; novelty, Eloquence and old Mac
/// voices (com.apple.speech.synthesis.voice.*) are never chosen automatically.
@Suite struct LocalVoiceSelectionSystemListTests {
    static func voice(_ id: String, _ name: String, _ language: String, _ quality: LocalVoice.Quality, novelty: Bool = false) -> LocalVoice {
        LocalVoice(id: id, name: name, language: language, quality: quality, isNovelty: novelty)
    }

    static func compact(_ language: String, _ name: String) -> LocalVoice {
        voice("com.apple.voice.compact.\(language).\(name)", name, language, .compact)
    }

    static func superCompact(_ language: String, _ name: String) -> LocalVoice {
        voice("com.apple.voice.super-compact.\(language).\(name)", name, language, .superCompact)
    }

    static func eloquence(_ language: String) -> [LocalVoice] {
        ["Eddy", "Flo", "Grandma", "Grandpa", "Reed", "Rocko", "Sandy", "Shelley"].map {
            voice("com.apple.eloquence.\(language).\($0)", $0, language, .superCompact, novelty: true)
        }
    }

    /// The old Mac voices: compact by the system's quality, no novelty trait on these four.
    static let oldMac = ["Fred", "Junior", "Kathy", "Ralph"].map {
        voice("com.apple.speech.synthesis.voice.\($0)", $0, "en-US", .compact, novelty: true)
    }

    /// The old Mac voices that carry the system's novelty trait.
    static let novelties = ["Albert", "Bad News", "Bahh", "Bells", "Boing", "Bubbles", "Cellos", "Good News", "Zarvox"].map {
        voice("com.apple.speech.synthesis.voice.\($0.replacingOccurrences(of: " ", with: ""))", $0, "en-US", .compact, novelty: true)
    }

    static let samantha = compact("en-US", "Samantha")
    static let samanthaSuperCompact = superCompact("en-US", "Samantha")
    static let others = [
        superCompact("en-GB", "Daniel"), superCompact("en-AU", "Karen"), superCompact("en-IE", "Moira"),
        superCompact("en-IN", "Rishi"), superCompact("en-ZA", "Tessa"),
    ]
    static let tingting = compact("zh-CN", "Tingting")
    static let tingtingSuperCompact = superCompact("zh-CN", "Tingting")
    static let meijia = compact("zh-TW", "Meijia")
    static let meijiaSuperCompact = superCompact("zh-TW", "Meijia")
    /// iOS 27 lists the Cantonese voices under yue-HK; their identifiers say zh-HK.
    static let sinji = voice("com.apple.voice.compact.zh-HK.Sinji", "Sinji", "yue-HK", .compact)

    /// In the system's order: old Mac voices and Eloquence voices listed before Samantha.
    static let english = eloquence("en-US") + novelties + oldMac + [samanthaSuperCompact, samantha] + others + eloquence("en-GB")
    static let chinese = eloquence("zh-CN") + eloquence("zh-TW") + [sinji, meijiaSuperCompact, meijia, tingtingSuperCompact, tingting]
    static let all = chinese + english

    static let unitedStates = Locale(identifier: "en_US")
    static let britain = Locale(identifier: "en_GB")
    static let mainland = Locale(identifier: "zh-Hans_CN")
    static let taiwan = Locale(identifier: "zh-Hant_TW")
    static let hongKong = Locale(identifier: "zh-Hant_HK")

    static func ids(_ language: String?, pick: String? = nil, in voices: [LocalVoice] = all, locale: Locale) -> [String] {
        LocalVoiceSelection.candidates(installed: voices, preferredID: pick, language: language, userLocale: locale).map(\.id)
    }

    static let englishOthers = others.map(\.id)

    // MARK: - English

    /// The bundled sample (Alice’s Adventures in Wonderland) is tagged "en": Samantha, not Fred (whose name
    /// sorted first while no voice matched "en" exactly).
    @Test(arguments: [unitedStates, mainland, taiwan])
    func anEnglishBookWithoutARegionGetsSamantha(locale: Locale) {
        #expect(Self.ids("en", locale: locale) == [Self.samantha.id, Self.samanthaSuperCompact.id] + Self.englishOthers)
    }

    @Test func noOldMacEloquenceOrNoveltyVoiceIsChosenAutomatically() {
        for language in ["en", "en-US", "en-GB", "en-NZ", "zh", "zh-CN", "zh-TW", nil] {
            let ranked = Self.ids(language, locale: Self.unitedStates)
            #expect(!ranked.isEmpty)
            #expect(!ranked.contains { $0.hasPrefix("com.apple.speech.synthesis.") || $0.hasPrefix("com.apple.eloquence.") })
        }
    }

    /// The user's own region breaks ties within a tier: of the simulator's voices only
    /// Samantha is compact, so she reads, and Daniel comes first of the super-compact ones;
    /// once Daniel is compact too (after use), he reads.
    @Test func aBritishUsersRegionBreaksTiesWithinATier() {
        #expect(Self.ids("en", locale: Self.britain).prefix(3) == [
            Self.samantha.id, "com.apple.voice.super-compact.en-GB.Daniel", Self.samanthaSuperCompact.id,
        ])
        let danielCompact = Self.compact("en-GB", "Daniel")
        let afterUse = Self.english.filter { $0.id != "com.apple.voice.super-compact.en-GB.Daniel" } + [danielCompact]
        #expect(Self.ids("en", in: afterUse, locale: Self.britain).prefix(3) == [
            danielCompact.id, Self.samantha.id, Self.samanthaSuperCompact.id,
        ])
        #expect(Self.ids("en", in: afterUse, locale: Self.unitedStates).prefix(3) == [
            Self.samantha.id, danielCompact.id, Self.samanthaSuperCompact.id,
        ])
    }

    /// An installed Premium or Enhanced voice is never passed over for a lower tier of the
    /// user's region when the tag names no region (the app's Get More Voices points to them);
    /// a region the tag names still comes first.
    @Test func aBetterTierOfTheUsualRegionBeatsALowerTierOfTheUsersRegion() {
        let ava = Self.voice("com.apple.voice.premium.en-US.Ava", "Ava (Premium)", "en-US", .premium)
        let samanthaEnhanced = Self.voice("com.apple.voice.enhanced.en-US.Samantha", "Samantha (Enhanced)", "en-US", .enhanced)
        let english = Self.english + [ava, samanthaEnhanced]
        for locale in [Self.britain, Locale(identifier: "en_AU"), Locale(identifier: "en_IN")] {
            #expect(Self.ids("en", in: english, locale: locale).prefix(3) == [ava.id, samanthaEnhanced.id, Self.samantha.id])
        }
        #expect(Self.ids("en-GB", in: english, locale: Self.unitedStates).prefix(2) == [
            "com.apple.voice.super-compact.en-GB.Daniel", ava.id,
        ])
        let yushu = Self.voice("com.apple.voice.premium.zh-CN.Yu-shu", "Yu-shu (Premium)", "zh-CN", .premium)
        let chinese = Self.chinese + [yushu]
        #expect(Self.ids("zh", in: chinese, locale: Self.taiwan).first == yushu.id)
        // In Hong Kong a Chinese book is read in Cantonese first, whatever the tier.
        #expect(Self.ids("zh", in: chinese, locale: Self.hongKong).prefix(2) == [Self.sinji.id, yushu.id])
        #expect(Self.ids("zh-TW", in: chinese, locale: Self.unitedStates).prefix(2) == [Self.meijia.id, Self.meijiaSuperCompact.id])
        #expect(Self.ids("zh-HK", in: chinese, locale: Self.unitedStates).first == Self.sinji.id)
    }

    @Test(arguments: [unitedStates, mainland])
    func theBooksRegionComesFirstThenTheLanguagesUsualOne(locale: Locale) {
        #expect(Self.ids("en-GB", locale: locale) == [
            "com.apple.voice.super-compact.en-GB.Daniel", Self.samantha.id, Self.samanthaSuperCompact.id,
            "com.apple.voice.super-compact.en-AU.Karen", "com.apple.voice.super-compact.en-IE.Moira",
            "com.apple.voice.super-compact.en-IN.Rishi", "com.apple.voice.super-compact.en-ZA.Tessa",
        ])
        // A British user's own region does not override the book's.
        #expect(Self.ids("en-AU", locale: Self.britain).prefix(2) == ["com.apple.voice.super-compact.en-AU.Karen", Self.samantha.id])
        // A region no voice has: the language's usual region first.
        #expect(Self.ids("en-NZ", locale: locale).first == Self.samantha.id)
    }

    @Test func theUsersPickOfAnOldMacOrEloquenceVoiceComesFirst() {
        let fred = "com.apple.speech.synthesis.voice.Fred"
        let picked = Self.ids("en", pick: fred, locale: Self.unitedStates)
        #expect(picked == [fred, Self.samantha.id, Self.samanthaSuperCompact.id] + Self.englishOthers)
        #expect(Self.ids("en-GB", pick: fred, locale: Self.britain).prefix(2) == [fred, "com.apple.voice.super-compact.en-GB.Daniel"])
        let eddy = "com.apple.eloquence.en-GB.Eddy"
        #expect(Self.ids("en-US", pick: eddy, locale: Self.unitedStates).prefix(2) == [eddy, Self.samantha.id])
        // A pick of another language is passed over: Fred does not read a Chinese book.
        #expect(Self.ids("zh", pick: fred, locale: Self.unitedStates).first == Self.tingting.id)
        #expect(!Self.ids("zh", pick: fred, locale: Self.unitedStates).contains(fred))
    }

    /// Samantha's identifier changes from super-compact to compact after use: the choice
    /// is Samantha before and after, and a pick of the old identifier follows her to the new
    /// one.
    @Test func samanthaStaysTheChoiceWhenHerIdentifierChanges() {
        let before = Self.english.filter { $0.id != Self.samantha.id }
        let after = Self.english.filter { $0.id != Self.samanthaSuperCompact.id }
        for language in ["en", "en-US"] {
            #expect(Self.ids(language, in: before, locale: Self.mainland).first == Self.samanthaSuperCompact.id)
            #expect(Self.ids(language, in: after, locale: Self.mainland).first == Self.samantha.id)
            let stalePick = Self.ids(language, pick: Self.samanthaSuperCompact.id, in: after, locale: Self.mainland)
            #expect(stalePick == [Self.samantha.id] + Self.englishOthers)
        }
        // Both listed: the compact one first, the same voice next.
        #expect(Self.ids("en", in: Self.english, locale: Self.mainland).prefix(2) == [Self.samantha.id, Self.samanthaSuperCompact.id])
        // A stale pick of a Chinese book's voice: Tingting, compact or super-compact.
        let chineseAfter = Self.chinese.filter { $0.id != Self.tingtingSuperCompact.id }
        #expect(Self.ids("zh", pick: Self.tingtingSuperCompact.id, in: chineseAfter, locale: Self.unitedStates).first == Self.tingting.id)
    }

    /// A pick of super-compact Daniel, played once, finds him again as compact Daniel: he
    /// keeps reading, an "en" book of a US user included, and the settings list checks him.
    @Test func aPickFollowsItsVoiceToItsNewIdentifier() {
        let stale = "com.apple.voice.super-compact.en-GB.Daniel"
        let danielCompact = Self.compact("en-GB", "Daniel")
        let afterUse = Self.english.filter { $0.id != stale } + [danielCompact]
        for language in ["en-GB", "en", "en-US"] {
            #expect(Self.ids(language, pick: stale, in: afterUse, locale: Self.unitedStates).first == danielCompact.id)
        }
        #expect(LocalVoiceSelection.pick(stale, in: afterUse)?.id == danielCompact.id)
        // The best tier of him installed; the exact identifier while it is listed.
        let danielEnhanced = Self.voice("com.apple.voice.enhanced.en-GB.Daniel", "Daniel (Enhanced)", "en-GB", .enhanced)
        #expect(LocalVoiceSelection.pick(stale, in: afterUse + [danielEnhanced])?.id == danielEnhanced.id)
        #expect(LocalVoiceSelection.pick(stale, in: Self.english + [danielCompact])?.id == stale)
        // Another language's voice, or one gone in every tier: the automatic choice.
        #expect(Self.ids("zh", pick: stale, in: afterUse + Self.chinese, locale: Self.unitedStates).first == Self.tingting.id)
        let gone = Self.english.filter { $0.id != stale }
        #expect(LocalVoiceSelection.pick(stale, in: gone) == nil)
        #expect(Self.ids("en-GB", pick: stale, in: gone, locale: Self.unitedStates).first == Self.samantha.id)
        // Identifiers of another shape are matched exactly or not at all.
        #expect(LocalVoiceSelection.pick("com.apple.eloquence.en-GB.Eddy", in: Self.english.filter { $0.name != "Eddy" }) == nil)
        #expect(VoiceIdentifierShape.sameVoiceKey(stale) == "en-GB.Daniel")
        #expect(VoiceIdentifierShape.sameVoiceKey("com.apple.voice.premium.zh-CN-u-sd-cnsc.Fangfang") == "zh-CN-u-sd-cnsc.Fangfang")
        for other in ["com.apple.eloquence.en-GB.Eddy", "com.apple.speech.synthesis.voice.Fred", "com.apple.voice.compact", "com.apple.voice.compact.Daniel", "x.y"] {
            #expect(VoiceIdentifierShape.sameVoiceKey(other) == nil, "\(other)")
        }
    }

    // MARK: - Chinese

    /// Tingting, then the other Mandarin voices tier by tier, a mainland voice first within
    /// each; the Cantonese voice last.
    @Test(arguments: [unitedStates, mainland, britain])
    func aChineseBookWithoutARegionGetsTingtingThenTheOtherVoicesByTier(locale: Locale) {
        #expect(Self.ids("zh", locale: locale) == [
            Self.tingting.id, Self.meijia.id, Self.tingtingSuperCompact.id, Self.meijiaSuperCompact.id, Self.sinji.id,
        ])
    }

    /// The user's own region breaks ties within a tier; in Hong Kong, Cantonese comes first.
    @Test func aUserInTaiwanOrHongKongHearsAChineseBookWithoutARegionInTheirOwnRegionsVoiceWithinATier() {
        #expect(Self.ids("zh", locale: Self.taiwan) == [
            Self.meijia.id, Self.tingting.id, Self.meijiaSuperCompact.id, Self.tingtingSuperCompact.id, Self.sinji.id,
        ])
        #expect(Self.ids("zh", locale: Self.hongKong) == [
            Self.sinji.id, Self.tingting.id, Self.meijia.id, Self.tingtingSuperCompact.id, Self.meijiaSuperCompact.id,
        ])
    }

    /// Cantonese and Mandarin are two languages, not two accents: an Enhanced Cantonese voice
    /// does not read a Chinese book without a region before a compact Mandarin one, except
    /// for a user in Hong Kong or Macau.
    @Test func aBetterCantoneseVoiceDoesNotReadAMandarinBook() {
        let sinjiEnhanced = Self.voice("com.apple.voice.enhanced.zh-HK.Sinji", "Sinji (Enhanced)", "yue-HK", .enhanced)
        let chinese = Self.chinese + [sinjiEnhanced]
        for locale in [Self.unitedStates, Self.mainland, Self.taiwan, Self.britain] {
            let ids = Self.ids("zh", in: chinese, locale: locale)
            #expect(ids.first != sinjiEnhanced.id, "\(locale.identifier)")
            #expect(ids.suffix(2) == [sinjiEnhanced.id, Self.sinji.id], "\(locale.identifier)")
            #expect(Self.ids("zh-Hans", in: chinese, locale: locale).first == Self.tingting.id, "\(locale.identifier)")
        }
        for locale in [Self.hongKong, Locale(identifier: "zh-Hant_MO")] {
            #expect(Self.ids("zh", in: chinese, locale: locale).prefix(2) == [sinjiEnhanced.id, Self.sinji.id], "\(locale.identifier)")
        }
        // A pick still comes first, and a Cantonese book still gets Cantonese.
        #expect(Self.ids("zh", pick: sinjiEnhanced.id, in: chinese, locale: Self.mainland).first == sinjiEnhanced.id)
        #expect(Self.ids("yue", in: chinese, locale: Self.mainland).first == sinjiEnhanced.id)
    }

    @Test(arguments: [unitedStates, mainland, taiwan])
    func aTaiwanBookGetsMeijiaThenAMandarinVoiceBeforeCantonese(locale: Locale) {
        #expect(Self.ids("zh-TW", locale: locale) == [
            Self.meijia.id, Self.meijiaSuperCompact.id, Self.tingting.id, Self.tingtingSuperCompact.id, Self.sinji.id,
        ])
        #expect(Self.ids("zh-CN", locale: locale).prefix(2) == [Self.tingting.id, Self.tingtingSuperCompact.id])
    }

    /// The script the tag names picks the region (Hans: CN, Hant: TW), unless the user's
    /// own locale is of that language and script.
    @Test func aTagsScriptPicksTheRegion() {
        #expect(Self.ids("zh-Hant", locale: Self.unitedStates).first == Self.meijia.id)
        #expect(Self.ids("zh-Hant", locale: Self.mainland).first == Self.meijia.id)
        #expect(Self.ids("zh-Hant", locale: Self.hongKong).first == Self.sinji.id)
        #expect(Self.ids("zh-Hans", locale: Self.taiwan).first == Self.tingting.id)
        #expect(Self.ids("zh-Hans", locale: Self.unitedStates).first == Self.tingting.id)
    }

    /// Tags are read in the system's canonical form; Cantonese is read as Chinese of Hong
    /// Kong, as the system lists its Cantonese voices (yue-HK, or zh-HK before iOS 27).
    @Test func tagsAreReadInTheirCanonicalForm() {
        let us = Self.unitedStates
        for language in ["eng", "EN", "en_us", "eng-US"] {
            #expect(Self.ids(language, locale: us).first == Self.samantha.id, "\(language)")
        }
        for language in ["zho", "chi", "cmn", "zh-cmn", "cmn-Hans-CN"] {
            #expect(Self.ids(language, locale: us).first == Self.tingting.id, "\(language)")
        }
        let carmit = Self.compact("he-IL", "Carmit")
        #expect(Self.ids("iw", in: Self.all + [carmit], locale: us) == [carmit.id])
        for language in ["yue", "yue-Hant-HK", "yue-Hans-CN", "zh-yue", "YUE_HK", "zh-HK", "zh-Hant-HK"] {
            #expect(Self.ids(language, locale: us).prefix(2) == [Self.sinji.id, Self.tingting.id], "\(language)")
        }
        // Listed as zh-HK, Sinji is the same voice.
        let sinjiAsZhHK = Self.voice(Self.sinji.id, "Sinji", "zh-HK", .compact)
        let earlier = Self.chinese.filter { $0.id != Self.sinji.id } + [sinjiAsZhHK]
        #expect(Self.ids("yue", in: earlier, locale: us).first == Self.sinji.id)
        #expect(Self.ids("zh-TW", in: earlier, locale: us).last == Self.sinji.id)
        // A pick of Sinji reads a Chinese book; a Cantonese one falls back on Mandarin.
        #expect(Self.ids("zh-CN", pick: Self.sinji.id, locale: us).prefix(2) == [Self.sinji.id, Self.tingting.id])
        let mandarinOnly = Self.chinese.filter { $0.id != Self.sinji.id }
        #expect(Self.ids("yue", in: mandarinOnly, locale: us).first == Self.tingting.id)
    }

    @Test(arguments: [unitedStates, taiwan])
    func aBookWithNoUsableTagIsStillReadAsMainlandChinese(locale: Locale) {
        for language in [nil, "", "und", "fr-FR", "x-private"] {
            #expect(Self.ids(language, locale: locale).first == Self.tingting.id, "\(language ?? "nil")")
        }
    }
}
