import SwiftUI

/// The replacement guide (decision 121; `ReplacementGuide` has what it says): opened by the
/// question mark on the Replacements page and by Learn About Regular Expressions in the
/// editor. Basics, then the basics of regular expressions, then Advanced; each entry is a
/// plain sentence and, where one helps, an example: what to type, and a passage before and
/// after. Try This hands the example to whoever opened the guide: the page opens the editor
/// with it, the editor fills itself and comes back.
struct ReplacementGuideView: View {
    let onTry: (ReplacementGuide.Example) -> Void
    /// Chooses the examples' language.
    var appLanguage = ReplacementGuide.appLanguage

    var body: some View {
        List {
            ForEach(ReplacementGuide.parts) { part in
                Section {
                    if let introduction = part.introduction {
                        Text(verbatim: String(localized: introduction))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(part.entries) { entry in
                        ReplacementGuideEntryView(entry: entry, appLanguage: appLanguage, onTry: onTry)
                    }
                } header: {
                    Text(part.title)
                }
            }
        }
        .navigationTitle("Replacement Guide")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // An empty trailing item. With no bar item on this page, an iPad's bar drew the
            // Contents page's control without its capsule all the way back and added the
            // capsule when the transition had ended; with an item it comes with the control.
            ToolbarItem(placement: .topBarTrailing) {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

/// One entry of the guide: its title with the symbols it is about, its sentence, and its
/// example with Try This.
private struct ReplacementGuideEntryView: View {
    let entry: ReplacementGuide.Entry
    let appLanguage: String
    let onTry: (ReplacementGuide.Example) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Side by side where both fit, else the symbols under the title (large text).
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    title
                    Spacer(minLength: 0)
                    symbols
                }
                VStack(alignment: .leading, spacing: 4) {
                    title
                    symbols
                }
            }
            // Verbatim: the sentences name symbols that Markdown would take for its own.
            Text(verbatim: String(localized: entry.text))
                .fixedSize(horizontal: false, vertical: true)
            if let example = entry.example {
                ReplacementGuideExampleView(example: example, sample: example.sample(appLanguage: appLanguage))
                Button("Try This") { onTry(example) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("replacementGuide.try.\(entry.id)")
            }
        }
        .padding(.vertical, 4)
    }

    private var title: some View {
        Text(entry.title)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var symbols: some View {
        if let symbols = entry.symbols {
            Text(verbatim: symbols)
                .font(.body.monospaced().weight(.semibold))
                .foregroundStyle(.tint)
                .lineLimit(1)
        }
    }
}

/// An example as the guide shows it: the editor's fields as they would be filled, then a
/// passage before and after.
private struct ReplacementGuideExampleView: View {
    let example: ReplacementGuide.Example
    let sample: ReplacementGuide.Sample

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(Text("Find"), ReplacementText.visible(sample.find), isCode: true)
            field(
                example.kind == .text ? Text("Replace With") : Text("Read As"),
                sample.replacement.isEmpty
                    ? String(localized: "Left Empty", comment: "Replacement guide: an example's Replace With has nothing in it.")
                    : ReplacementText.visible(sample.replacement),
                isCode: !sample.replacement.isEmpty)
            if example.isRegex {
                field(Text("Regular Expression"), String(localized: "On"), isCode: false)
            }
            Divider()
            field(Text("Before", comment: "Replacement guide: a passage as the book has it."), sample.before, isCode: false)
            field(
                example.kind == .text
                    ? Text("After", comment: "Replacement guide: the passage with the rule applied.")
                    : Text("Read Aloud As", comment: "Replacement guide: the passage as the voice reads it with the pronunciation."),
                sample.after, isCode: false)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
    }

    /// A small label over its value; one element for VoiceOver.
    private func field(_ label: Text, _ value: String, isCode: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            label
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(isCode ? .callout.monospaced() : .callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
