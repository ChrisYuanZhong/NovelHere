import Foundation
import TTSConfig

/// Display order for language pickers and voice sections. Keep both Chinese
/// scripts under a single sort name even when their translated names differ.
struct AppLanguageOrder {
    private let app: Locale.Language
    private let preference: AzureVoicePreference

    init(appLanguage: String = Bundle.main.preferredLocalizations.first ?? "en") {
        app = Locale.Language(identifier: appLanguage)
        preference = AzureVoicePreference(appLocale: appLanguage)
    }

    func sorted(_ tags: [String]) -> [String] {
        sorted(tags, language: \.self) { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
    }

    func sorted<Item>(_ items: [Item], language: (Item) -> String, title: (Item) -> String) -> [Item] {
        let chinese = Locale.current.localizedString(forLanguageCode: "zh") ?? "zh"
        let traditionalFirst = app.languageCode == .chinese && app.script == .hanTraditional
        return items.map { item in
            let tag = language(item)
            let locale = Locale.Language(identifier: tag)
            let matchesApp = locale.languageCode == app.languageCode
            let priority = matchesApp ? 0 : locale.languageCode == .english ? 1 : 2
            let isChinese = locale.languageCode == .chinese
            let name = title(item)
            let script = isChinese && (locale.script == .hanTraditional) != traditionalFirst ? 1 : 0
            let region = matchesApp ? preference.rank(tag) : 0
            return (item: item, priority: priority, group: isChinese ? chinese : name,
                    script: script, region: region, name: name, tag: tag)
        }.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            if lhs.priority == 2 {
                let group = lhs.group.localizedStandardCompare(rhs.group)
                if group != .orderedSame { return group == .orderedAscending }
            }
            if lhs.script != rhs.script { return lhs.script < rhs.script }
            if lhs.region != rhs.region { return lhs.region < rhs.region }
            let name = lhs.name.localizedStandardCompare(rhs.name)
            return name == .orderedSame ? lhs.tag < rhs.tag : name == .orderedAscending
        }.map(\.item)
    }
}
