import SwiftUI

/// What's an OpenAI-Compatible Server? (decision 124; `OpenAICompatibleGuide` has what it
/// says), pushed by the row under the key on the setup's first page. Laid out like How to
/// Get a Key (`AzureKeyGuideView`): an intro with no header, two numbered steps, then the
/// other sections; link rows that open Safari, each with a note under its title; a
/// troubleshooting line that starts with the app's message in semibold; and an empty last
/// section with the "Written in …" footer. Every string is shown verbatim: the text holds
/// addresses, `/v1` and JSON, which Markdown could take for its own.
struct OpenAICompatibleGuideView: View {
    /// The guide's language: the app's.
    var locale = OpenAICompatibleGuide.appLocale

    var body: some View {
        List {
            ForEach(OpenAICompatibleGuide.sections(locale: locale)) { section in
                if let header = section.header {
                    Section {
                        blocks(of: section)
                    } header: {
                        Text(verbatim: header)
                    }
                } else {
                    Section {
                        blocks(of: section)
                    }
                }
            }

            Section {
            } footer: {
                Text(verbatim: OpenAICompatibleGuide.string(OpenAICompatibleGuide.footer, locale))
            }
        }
        .navigationTitle(OpenAICompatibleGuide.string(OpenAICompatibleGuide.title, locale))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func blocks(of section: OpenAICompatibleGuide.Section) -> some View {
        ForEach(section.blocks) { block in
            switch block.content {
            case .paragraph(let text):
                Text(verbatim: text)
            case .link(let title, let note, let url):
                Link(destination: url) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: title)
                            // Gray, as a row's second line: `.secondary` alone would be
                            // a paler shade of the link's tint.
                            Text(verbatim: note)
                                .font(.subheadline)
                                .foregroundStyle(Color.secondary)
                        }
                    } icon: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                }
            case .trouble(let message, let fix):
                Text(Self.troubleLine(message: message, fix: fix, locale: locale))
            }
        }
    }

    /// The message in the body font's semibold, then the fix: after a space in English, and
    /// straight after the closing quote in Chinese, which takes no space beside its
    /// full-width punctuation.
    static func troubleLine(message: String, fix: String, locale: Locale) -> AttributedString {
        var line = AttributedString(message)
        line.swiftUI.font = .body.weight(.semibold)
        let separator = locale.language.languageCode == .chinese ? "" : " "
        line.append(AttributedString(separator + fix))
        return line
    }
}

#Preview {
    NavigationStack { OpenAICompatibleGuideView() }
}

#Preview("Chinese") {
    NavigationStack { OpenAICompatibleGuideView(locale: Locale(identifier: "zh-Hans")) }
}
