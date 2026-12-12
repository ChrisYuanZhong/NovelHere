import Listening
import SwiftUI
import TTSConfig

/// The voice picker of the setup and the editor (design-2 §7.5): the region's voices in
/// sections by locale, Chinese and the app's language first, searchable by name, language
/// or locale, with the scopes All, Chinese and Multilingual. A row shows the name, the
/// gender and "Multilingual" / "Preview"; Fixed Speed voices come last in their section
/// with a badge. The chosen voice has a checkmark and is scrolled to; choosing one goes
/// back. Refresh fetches the list again (one request).
struct AzureVoicePicker: View {
    let catalog: AzureVoiceCatalog
    let selected: String?
    let choose: (AzureVoiceInfo) -> Void
    /// Fetches the list again; nil hides Refresh.
    var refresh: (() async -> String?)?

    @Environment(\.dismiss) private var dismiss
    /// The search field's text, and what the list is narrowed to: its committed text
    /// (`onCommittedTextChange`).
    @State private var query = ""
    @State private var searchedQuery = ""
    @State private var scope = AzureVoiceScope.all
    @State private var isRefreshing = false
    @State private var refreshFailure: String?
    /// The catalog's sections, prepared once per catalog, and the last search's.
    @State private var prepared = AzureVoiceSections.Cache()

    var body: some View {
        let sections = prepared.sections(
            of: catalog, matching: searchedQuery, scope: scope, appLanguage: AzureSetupText.appLanguage)
        ScrollViewReader { proxy in
            List {
                ForEach(sections, id: \.locale) { section in
                    Section(section.title) {
                        ForEach(section.voices) { voice in
                            row(voice)
                        }
                    }
                }
                // The synthetic-voice disclosure (PLAN 14), under the list.
                if !sections.isEmpty {
                    Section {
                    } footer: {
                        Text("All voices in NovelHere are computer-generated, not human narrators.")
                    }
                }
            }
            .readableWidth()
            .overlay {
                if sections.isEmpty { ContentUnavailableView.search(text: searchedQuery) }
            }
            .onAppear {
                if let selected { proxy.scrollTo(selected, anchor: .center) }
            }
        }
        .searchable(text: $query, prompt: Text("Name, Language or Locale"))
        .onCommittedTextChange(of: query) { searchedQuery = $0 }
        .searchScopes($scope) {
            ForEach(AzureVoiceScope.allCases, id: \.self) { scope in
                Text(scope.title).tag(scope)
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let refresh {
                ToolbarItem(placement: .primaryAction) {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            isRefreshing = true
                            Task {
                                refreshFailure = await refresh()
                                isRefreshing = false
                            }
                        }
                    }
                }
            }
        }
        .alert(
            Text("Couldn't Refresh the Voices", comment: "Voice picker: the title of the alert when Refresh failed; the message says why."),
            isPresented: Binding(get: { refreshFailure != nil }, set: { if !$0 { refreshFailure = nil } }),
            presenting: refreshFailure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(verbatim: failure)
        }
    }

    private func row(_ voice: AzureVoiceInfo) -> some View {
        let isChosen = voice.shortName == selected
        return Button {
            choose(voice)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: AzureSetupText.voiceName(voice))
                        if voice.isFixedSpeed {
                            Text("Fixed Speed")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: .capsule)
                        }
                    }
                    let details = AzureSetupText.details(voice)
                    if !details.isEmpty {
                        Text(verbatim: details)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if voice.isFixedSpeed {
                        Text("Can't change speed or pitch")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if isChosen {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .tint(.primary)
        .id(voice.shortName)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The picker's search scopes.
enum AzureVoiceScope: CaseIterable, Hashable {
    case all, chinese, multilingual

    var title: LocalizedStringKey {
        switch self {
        case .all: "All"
        case .chinese: "Chinese"
        case .multilingual: "Multilingual"
        }
    }
}

/// The picker's sections: the voices that match the search and the scope, grouped by
/// locale. Chinese locales first (zh-CN, zh-TW, zh-HK, then the other Chinese ones), then
/// the app language's, then the rest by name. In a section the voices go by name, Fixed
/// Speed voices last.
///
/// Prepared once per catalog: the grouping, both sorts, each voice's name and its search
/// text are worked out then, so a search or a scope only filters the prepared list, in its
/// order (a region lists about 900 voices in 150 locales).
struct AzureVoiceSections {
    struct Section: Equatable {
        var locale: String
        var title: String
        var voices: [AzureVoiceInfo]
    }

    /// A voice as the search reads it.
    private struct Entry {
        var voice: AzureVoiceInfo
        /// Its id, names, locale and language, one per line.
        var searchText: String
        var isChinese: Bool
    }

    private struct PreparedSection {
        var locale: String
        var title: String
        var entries: [Entry]
    }

    private let prepared: [PreparedSection]

    init(voices: [AzureVoiceInfo], appLanguage: String) {
        var byLocale: [String: [AzureVoiceInfo]] = [:]
        for voice in voices { byLocale[voice.locale, default: []].append(voice) }
        prepared = byLocale.map { locale, voices in
            let names = voices.map { AzureSetupText.voiceName($0, appLanguage: appLanguage) }
            let sorted = zip(voices, names).sorted { lhs, rhs in
                if lhs.0.isFixedSpeed != rhs.0.isFixedSpeed { return !lhs.0.isFixedSpeed }
                return lhs.1.localizedStandardCompare(rhs.1) == .orderedAscending
            }.map(\.0)
            let languageName = AzureSetupText.languageName(locale)
            let isChinese = Self.chineseLanguages.contains(Self.languageCode(locale))
            let entries = sorted.map { voice in
                let fields = [voice.shortName, voice.displayName, voice.localName, voice.locale, voice.localeName, languageName]
                return Entry(voice: voice, searchText: fields.compactMap(\.self).joined(separator: "\n"), isChinese: isChinese)
            }
            return PreparedSection(locale: locale, title: Self.title(of: locale, voices: sorted), entries: entries)
        }
        .map { section in (section, Self.rank(section.locale, appLanguage: appLanguage)) }
        .sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.0.title.localizedStandardCompare(rhs.0.title) == .orderedAscending
        }
        .map(\.0)
    }

    /// The sections of the voices that match `query` and `scope`, in the prepared order.
    func sections(matching query: String, scope: AzureVoiceScope) -> [Section] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return prepared.compactMap { section in
            let voices = section.entries.filter { Self.isIn(scope, $0) && Self.matches($0, query) }.map(\.voice)
            return voices.isEmpty ? nil : Section(locale: section.locale, title: section.title, voices: voices)
        }
    }

    /// The sections of `voices` in one go.
    static func sections(
        of voices: [AzureVoiceInfo], matching query: String, scope: AzureVoiceScope, appLanguage: String
    ) -> [Section] {
        AzureVoiceSections(voices: voices, appLanguage: appLanguage).sections(matching: query, scope: scope)
    }

    /// 0–2 for zh-CN, zh-TW, zh-HK; 3 for another Chinese locale; 4 for the app language's;
    /// 5 for the rest.
    static func rank(_ locale: String, appLanguage: String) -> Int {
        if let index = ["zh-cn", "zh-tw", "zh-hk"].firstIndex(of: locale.lowercased()) { return index }
        let language = languageCode(locale)
        if chineseLanguages.contains(language) { return 3 }
        if language == languageCode(appLanguage) { return 4 }
        return 5
    }

    /// Chinese: Mandarin, Cantonese and Wu.
    static let chineseLanguages: Set<String> = ["zh", "yue", "wuu"]

    private static func isIn(_ scope: AzureVoiceScope, _ entry: Entry) -> Bool {
        switch scope {
        case .all: true
        case .chinese: entry.isChinese
        case .multilingual: entry.voice.isMultilingual
        }
    }

    /// The search text holds no line break, so a query never matches across two fields.
    private static func matches(_ entry: Entry, _ query: String) -> Bool {
        query.isEmpty || entry.searchText.localizedStandardContains(query)
    }

    private static func title(of locale: String, voices: [AzureVoiceInfo]) -> String {
        Locale.current.localizedString(forIdentifier: locale) ?? voices.first?.localeName ?? locale
    }

    private static func languageCode(_ identifier: String) -> String {
        identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
    }
}

extension AzureVoiceSections {
    /// The picker's prepared sections, kept across evaluations of its body: made again for
    /// another catalog (a Refresh) or language, filtered again for another search or scope.
    /// Not observed: it changes only with what the body reads anyway.
    final class Cache {
        private var catalogKey: CatalogKey?
        private var prepared: AzureVoiceSections?
        private var lastSearch: (query: String, scope: AzureVoiceScope, sections: [Section])?

        private struct CatalogKey: Equatable {
            var host: String
            var fetchedAt: Date
            var count: Int
            var appLanguage: String
        }

        func sections(
            of catalog: AzureVoiceCatalog, matching query: String, scope: AzureVoiceScope, appLanguage: String
        ) -> [Section] {
            let key = CatalogKey(
                host: catalog.host, fetchedAt: catalog.fetchedAt, count: catalog.voices.count, appLanguage: appLanguage)
            if key != catalogKey || prepared == nil {
                catalogKey = key
                prepared = AzureVoiceSections(voices: catalog.voices, appLanguage: appLanguage)
                lastSearch = nil
            }
            if let lastSearch, lastSearch.query == query, lastSearch.scope == scope { return lastSearch.sections }
            let sections = prepared?.sections(matching: query, scope: scope) ?? []
            lastSearch = (query, scope, sections)
            return sections
        }
    }
}
