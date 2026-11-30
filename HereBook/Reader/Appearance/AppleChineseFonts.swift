import Foundation

/// One of Apple's downloadable Chinese text families (design-2 §5.3): its CoreText family
/// name, the script it is made for, and the name the font list shows until the font is on
/// the device (then the font's own localized name, `InstalledFontFamily.displayName`).
nonisolated struct AppleChineseFont: Sendable, Hashable, Identifiable {
    enum Script: Sendable, Hashable {
        case simplified
        case traditional
    }

    /// `kCTFontFamilyNameAttribute`, and what `ReaderFont.family` holds once chosen.
    let family: String
    let script: Script
    let catalogName: LocalizedStringResource

    var id: String { family }

    /// The catalog's name in the app's language.
    var displayName: String { String(localized: catalogName) }

    static func == (lhs: AppleChineseFont, rhs: AppleChineseFont) -> Bool {
        lhs.family == rhs.family && lhs.script == rhs.script
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(family)
        hasher.combine(script)
    }
}

/// Apple's downloadable Chinese families the font list offers (design-2 §5.3), from Apple's
/// System Fonts page (every one marked downloadable on iOS): pure data. There is no API
/// that lists the catalog. Legacy duplicates (STSong, STKaiti, STHeiti, SimSong, Hei, Kai,
/// Apple LiGothic / LiSung) are left out, and so are BiauKai and Hiragino Sans CNS, which
/// the iOS 27 catalog does not know (`-HBFontReport probe`: the match ends without a
/// download offered). The probe checks each entry against the device's catalog.
nonisolated enum AppleChineseFonts {
    static let all: [AppleChineseFont] = simplified + traditional

    static let simplified: [AppleChineseFont] = [
        AppleChineseFont(family: "PingFang SC", script: .simplified, catalogName: LocalizedStringResource("PingFang SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (苹方-简).")),
        AppleChineseFont(family: "Songti SC", script: .simplified, catalogName: LocalizedStringResource("Songti SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (宋体-简).")),
        AppleChineseFont(family: "Kaiti SC", script: .simplified, catalogName: LocalizedStringResource("Kaiti SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (楷体-简).")),
        AppleChineseFont(family: "STFangsong", script: .simplified, catalogName: LocalizedStringResource("STFangsong", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (华文仿宋).")),
        AppleChineseFont(family: "Yuanti SC", script: .simplified, catalogName: LocalizedStringResource("Yuanti SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (圆体-简).")),
        AppleChineseFont(family: "Heiti SC", script: .simplified, catalogName: LocalizedStringResource("Heiti SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (黑体-简).")),
        AppleChineseFont(family: "Lantinghei SC", script: .simplified, catalogName: LocalizedStringResource("Lantinghei SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (兰亭黑-简).")),
        AppleChineseFont(family: "Hiragino Sans GB", script: .simplified, catalogName: LocalizedStringResource("Hiragino Sans GB", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (冬青黑体简体中文).")),
        AppleChineseFont(family: "Libian SC", script: .simplified, catalogName: LocalizedStringResource("Libian SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (隶变-简).")),
        AppleChineseFont(family: "Weibei SC", script: .simplified, catalogName: LocalizedStringResource("Weibei SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (魏碑-简).")),
        AppleChineseFont(family: "Xingkai SC", script: .simplified, catalogName: LocalizedStringResource("Xingkai SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (行楷-简).")),
        AppleChineseFont(family: "Hannotate SC", script: .simplified, catalogName: LocalizedStringResource("Hannotate SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (手札体-简).")),
        AppleChineseFont(family: "HanziPen SC", script: .simplified, catalogName: LocalizedStringResource("HanziPen SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (翩翩体-简).")),
        AppleChineseFont(family: "Wawati SC", script: .simplified, catalogName: LocalizedStringResource("Wawati SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (娃娃体-简).")),
        AppleChineseFont(family: "Baoli SC", script: .simplified, catalogName: LocalizedStringResource("Baoli SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (报隶-简).")),
        AppleChineseFont(family: "Yuppy SC", script: .simplified, catalogName: LocalizedStringResource("Yuppy SC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (雅痞-简).")),
    ]

    static let traditional: [AppleChineseFont] = [
        AppleChineseFont(family: "PingFang TC", script: .traditional, catalogName: LocalizedStringResource("PingFang TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (苹方-繁).")),
        AppleChineseFont(family: "PingFang HK", script: .traditional, catalogName: LocalizedStringResource("PingFang HK", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (苹方-港).")),
        AppleChineseFont(family: "Songti TC", script: .traditional, catalogName: LocalizedStringResource("Songti TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (宋体-繁).")),
        AppleChineseFont(family: "Kaiti TC", script: .traditional, catalogName: LocalizedStringResource("Kaiti TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (楷体-繁).")),
        AppleChineseFont(family: "Yuanti TC", script: .traditional, catalogName: LocalizedStringResource("Yuanti TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (圆体-繁).")),
        AppleChineseFont(family: "Heiti TC", script: .traditional, catalogName: LocalizedStringResource("Heiti TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (黑体-繁).")),
        AppleChineseFont(family: "Lantinghei TC", script: .traditional, catalogName: LocalizedStringResource("Lantinghei TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (兰亭黑-繁).")),
        AppleChineseFont(family: "LiSong Pro", script: .traditional, catalogName: LocalizedStringResource("LiSong Pro", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (俪宋 Pro).")),
        AppleChineseFont(family: "LiHei Pro", script: .traditional, catalogName: LocalizedStringResource("LiHei Pro", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (俪黑 Pro).")),
        AppleChineseFont(family: "Libian TC", script: .traditional, catalogName: LocalizedStringResource("Libian TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (隶变-繁).")),
        AppleChineseFont(family: "Weibei TC", script: .traditional, catalogName: LocalizedStringResource("Weibei TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (魏碑-繁).")),
        AppleChineseFont(family: "Xingkai TC", script: .traditional, catalogName: LocalizedStringResource("Xingkai TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (行楷-繁).")),
        AppleChineseFont(family: "Hannotate TC", script: .traditional, catalogName: LocalizedStringResource("Hannotate TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (手札体-繁).")),
        AppleChineseFont(family: "HanziPen TC", script: .traditional, catalogName: LocalizedStringResource("HanziPen TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (翩翩体-繁).")),
        AppleChineseFont(family: "Wawati TC", script: .traditional, catalogName: LocalizedStringResource("Wawati TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (娃娃体-繁).")),
        AppleChineseFont(family: "Baoli TC", script: .traditional, catalogName: LocalizedStringResource("Baoli TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (报隶-繁).")),
        AppleChineseFont(family: "Yuppy TC", script: .traditional, catalogName: LocalizedStringResource("Yuppy TC", comment: "Font list: Apple's downloadable Chinese font family, shown until it is on the device (雅痞-繁).")),
    ]

    /// The catalog's entry for a family, if it is one of Apple's downloadable Chinese ones.
    static func font(family: String) -> AppleChineseFont? {
        byFamily[family]
    }

    private static let byFamily = Dictionary(uniqueKeysWithValues: all.map { ($0.family, $0) })
}
