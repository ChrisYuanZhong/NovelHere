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
    @State private var query = ""
    @State private var scope = AzureVoiceScope.all
    @State private var isRefreshing = false
    @State private var refreshFailure: String?

    var body: some View {
        let sections = AzureVoiceSections.sections(
            of: catalog.voices, matching: query, scope: scope, appLanguage: AzureSetupText.appLanguage)
        ScrollViewReader { proxy in
            List {
                ForEach(sections, id: \.locale) { section in
                    Section(section.title) {
                        ForEach(section.voices) { voice in
                            row(voice)
                        }
                    }
                }
            }
            .overlay {
                if sections.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .onAppear {
                if let selected { proxy.scrollTo(selected, anchor: .center) }
            }
        }
        .searchable(text: $query, prompt: Text("Name, Language or Locale"))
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
            Text(verbatim: refreshFailure ?? ""),
            isPresented: Binding(get: { refreshFailure != nil }, set: { if !$0 { refreshFailure = nil } })
        ) {
            Button("OK") {}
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

/// The picker's sections (pure): the voices that match the search and the scope, grouped
/// by locale. Chinese locales first (zh-CN, zh-TW, zh-HK, then the other Chinese ones), then
/// the app language's, then the rest by name. In a section the voices go by name, Fixed
/// Speed voices last.
enum AzureVoiceSections {
    struct Section: Equatable {
        var locale: String
        var title: String
        var voices: [AzureVoiceInfo]
    }

    static func sections(
        of voices: [AzureVoiceInfo], matching query: String, scope: AzureVoiceScope, appLanguage: String
    ) -> [Section] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = voices.filter { isIn(scope, $0) && matches($0, query, appLanguage: appLanguage) }
        var byLocale: [String: [AzureVoiceInfo]] = [:]
        var order: [String] = []
        for voice in shown {
            if byLocale[voice.locale] == nil { order.append(voice.locale) }
            byLocale[voice.locale, default: []].append(voice)
        }
        let sections = order.map { locale in
            let voices = byLocale[locale, default: []].sorted { lhs, rhs in
                if lhs.isFixedSpeed != rhs.isFixedSpeed { return !lhs.isFixedSpeed }
                return AzureSetupText.voiceName(lhs, appLanguage: appLanguage)
                    .localizedStandardCompare(AzureSetupText.voiceName(rhs, appLanguage: appLanguage)) == .orderedAscending
            }
            return Section(locale: locale, title: title(of: locale, voices: voices), voices: voices)
        }
        return sections.sorted { lhs, rhs in
            let (left, right) = (rank(lhs.locale, appLanguage: appLanguage), rank(rhs.locale, appLanguage: appLanguage))
            if left != right { return left < right }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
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

    private static func isIn(_ scope: AzureVoiceScope, _ voice: AzureVoiceInfo) -> Bool {
        switch scope {
        case .all: true
        case .chinese: chineseLanguages.contains(languageCode(voice.locale))
        case .multilingual: voice.isMultilingual
        }
    }

    private static func matches(_ voice: AzureVoiceInfo, _ query: String, appLanguage: String) -> Bool {
        guard !query.isEmpty else { return true }
        let fields = [
            voice.shortName, voice.displayName, voice.localName, voice.locale, voice.localeName,
            AzureSetupText.languageName(voice.locale),
        ]
        return fields.contains { $0?.localizedStandardContains(query) == true }
    }

    private static func title(of locale: String, voices: [AzureVoiceInfo]) -> String {
        Locale.current.localizedString(forIdentifier: locale) ?? voices.first?.localeName ?? locale
    }

    private static func languageCode(_ identifier: String) -> String {
        identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
    }
}
