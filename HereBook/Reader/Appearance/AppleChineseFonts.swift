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
/// download offered). The probe checks each entry against the device's catalog. STKaiti and
/// STSong come with the Kaiti and Songti downloads (`companions`, `downloads`).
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

    /// Families Apple's downloads bring besides the catalog's (decision 77): legacy
    /// duplicates the list offers no download row for, listed like any installed family once
    /// on the device (decision 36's "Huawen Kaiti", 华文楷体), and named here for when the
    /// reader's font is one of them and not on the device.
    static let companions: [AppleChineseFont] = [
        AppleChineseFont(family: "STKaiti", script: .simplified, catalogName: LocalizedStringResource("STKaiti", comment: "The reader's font when it is Apple's STKaiti (华文楷体), which comes with the Kaiti download, and is not on the device: its name beside \"Not Downloaded\" (decision 77).")),
        AppleChineseFont(family: "STSong", script: .simplified, catalogName: LocalizedStringResource("STSong", comment: "The reader's font when it is Apple's STSong (华文宋体), which comes with the Songti download, and is not on the device: its name beside \"Not Downloaded\" (decision 77).")),
    ]

    /// The families each of Apple's downloads brings, the catalog's first: a match of any one
    /// of them makes all of them usable in the process (decision 77; the iOS 27.2 font
    /// catalog, `com_apple_MobileAsset_Font8`). A family not here comes alone.
    static let downloads: [[String]] = [
        ["PingFang SC", "PingFang TC", "PingFang HK", "PingFang MO"],
        ["Songti SC", "Songti TC", "STSong"],
        ["Kaiti SC", "Kaiti TC", "STKaiti"],
        ["Yuanti SC", "Yuanti TC"],
        ["Heiti SC", "Heiti TC"],
        ["Lantinghei SC", "Lantinghei TC"],
        ["Libian SC", "Libian TC"],
        ["Xingkai SC", "Xingkai TC"],
        ["Hannotate SC", "Hannotate TC"],
        ["HanziPen SC", "HanziPen TC"],
        ["Baoli SC", "Baoli TC"],
    ]

    /// The families in the order of their codes in the diagnostics log (decision 77). Frozen:
    /// a family is added at the end, none moved or removed, so every build's log reads the
    /// same.
    static let diagnosticOrder: [String] = [
        "PingFang SC", "Songti SC", "Kaiti SC", "STFangsong", "Yuanti SC", "Heiti SC", "Lantinghei SC",
        "Hiragino Sans GB", "Libian SC", "Weibei SC", "Xingkai SC", "Hannotate SC", "HanziPen SC", "Wawati SC",
        "Baoli SC", "Yuppy SC", "PingFang TC", "PingFang HK", "Songti TC", "Kaiti TC", "Yuanti TC", "Heiti TC",
        "Lantinghei TC", "LiSong Pro", "LiHei Pro", "Libian TC", "Weibei TC", "Xingkai TC", "Hannotate TC",
        "HanziPen TC", "Wawati TC", "Baoli TC", "Yuppy TC", "STKaiti", "STSong", "PingFang MO",
    ]

    /// The catalog's entry for a family, if it is one of Apple's downloadable Chinese ones.
    static func font(family: String) -> AppleChineseFont? {
        byFamily[family]
    }

    /// The entry for any of Apple's downloadable families the reader can name: the
    /// catalog's, or a companion.
    static func appleFont(family: String) -> AppleChineseFont? {
        byFamily[family] ?? companionsByFamily[family]
    }

    /// The families the download of `family` brings, the catalog's first; `[family]` for a
    /// family that comes alone or that no download brings.
    static func download(of family: String) -> [String] {
        downloadsByFamily[family] ?? [family]
    }

    /// The catalog family whose download brings `family`: itself for a catalog family, Kaiti
    /// SC for STKaiti, Songti SC for STSong; nil for a family no download of Apple's brings.
    static func catalogFamily(for family: String) -> String? {
        if byFamily[family] != nil { return family }
        return downloadsByFamily[family]?.first { byFamily[$0] != nil }
    }

    /// The family's code in the diagnostics log, which names no family: its place in
    /// `diagnosticOrder` from 1; 0 for any other family.
    static func diagnosticCode(of family: String) -> Int {
        diagnosticCodes[family] ?? 0
    }

    private static let byFamily = Dictionary(uniqueKeysWithValues: all.map { ($0.family, $0) })
    private static let companionsByFamily = Dictionary(uniqueKeysWithValues: companions.map { ($0.family, $0) })
    private static let downloadsByFamily = Dictionary(
        uniqueKeysWithValues: downloads.flatMap { download in download.map { ($0, download) } })
    private static let diagnosticCodes = Dictionary(
        uniqueKeysWithValues: diagnosticOrder.enumerated().map { ($0.element, $0.offset + 1) })
}
