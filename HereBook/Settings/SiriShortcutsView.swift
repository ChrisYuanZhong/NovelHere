import AppIntents
import SwiftUI

/// Settings → Siri Shortcuts / Siri 快捷指令 (requests-4 decision 24): the App Shortcuts in
/// the order people use them most, each with what it does and what to say, the Siri sleep
/// timer's length under its row, and Shortcuts at the end for anyone who wants their own
/// phrase. No create buttons (the owner confirmed): App Shortcuts work as soon as HereBook
/// is installed, and iOS has no way for an app to add a shortcut to the user's library.
struct SiriShortcutsView: View {
    var body: some View {
        Form {
            Section {
                SiriActionRow(
                    name: "Audiobook Continue", systemImage: "play.fill",
                    detail: "Plays the book you read or listened to last, from where you left off.",
                    phrase: "“Hey Siri, Audiobook Continue”")
                SiriActionRow(
                    name: "Audiobook Pause", systemImage: "pause.fill",
                    detail: "Pauses listening. Say “Audiobook Continue” to go on.",
                    phrase: "“Hey Siri, Audiobook Pause”")
                SiriActionRow(
                    name: "Audiobook Move", systemImage: "arrow.left.arrow.right",
                    detail: "Moves by the steps set in Skip Steps, or to the last or next sentence, paragraph or chapter.",
                    options: Self.options(NavigateOption.allCases, NavigateOption.caseDisplayRepresentations),
                    phrase: "“Hey Siri, Audiobook Last Paragraph”")
                SiriActionRow(
                    name: "Audiobook Sleep Timer", systemImage: "moon.zzz",
                    detail: "Stops listening after the length below. Add a length or “end of chapter” to the phrase for another one.",
                    phrase: "“Hey Siri, Audiobook Sleep Timer”")
                SiriSleepTimerLengthRow()
                SiriActionRow(
                    name: "Audiobook Speed", systemImage: "gauge.with.dots.needle.50percent",
                    detail: "Reads faster or slower, at normal speed, or at a speed from 0.5× to 2×.",
                    options: Self.options(SpeedOption.allCases, SpeedOption.caseDisplayRepresentations),
                    phrase: "“Hey Siri, Audiobook Faster”")
                SiriActionRow(
                    name: "Audiobook Where Am I", systemImage: "book.pages",
                    detail: "Tells you the book and chapter, how far you are, and the time left in the chapter.",
                    phrase: "“Hey Siri, Audiobook Where Am I”")
                SiriActionRow(
                    name: "Audiobook Switch Voice", systemImage: "person.wave.2",
                    detail: "Reads with the primary or the next cloud voice, the on-device voice, or chooses automatically.",
                    options: Self.options(VoiceOption.allCases, VoiceOption.caseDisplayRepresentations),
                    phrase: "“Hey Siri, Audiobook Use On-device Voice”")
            }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("These work as soon as HereBook is installed: say “Hey Siri” (or “Siri”) and the phrase. Each phrase must include Audiobook, HereBook or 听书, which is Apple’s rule for app shortcuts. To use other words, make your own shortcut in the Shortcuts app.")
            }
        }
        .navigationTitle("Siri Shortcuts")
    }

    /// An option list as the app's language writes it: "Faster, Slower, … or 2×". The
    /// options' plain names, their synonyms (the titles carry the "Audiobook" prefix for the
    /// Shortcuts app's tiles).
    private static func options<Option: Hashable>(
        _ all: [Option], _ representations: [Option: DisplayRepresentation]
    ) -> String {
        all.compactMap { option in
            representations[option].map { String(localized: $0.synonyms.first ?? $0.title) }
        }
        .formatted(.list(type: .or))
    }
}

/// One App Shortcut: its name, what it does, the options it takes, and what to say.
private struct SiriActionRow: View {
    let name: LocalizedStringResource
    let systemImage: String
    let detail: LocalizedStringResource
    var options: String?
    let phrase: LocalizedStringResource

    /// The icon column's width, as wide as a settings row's icon, so the names line up.
    @ScaledMetric(relativeTo: .headline) private var iconWidth = 28
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // The icon sits on the name's line, not in the middle of a tall row. At accessibility
        // sizes it goes, so the words keep the row's width.
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: systemImage)
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let options {
                    Text("Options: \(options)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(phrase)
                    .font(.subheadline.weight(.medium))
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The length "Audiobook Sleep Timer" runs when no length is said: a stepped system slider,
/// 5 to 60 minutes (its step ticks come with `step`), kept in `SiriSleepTimerLength`.
/// VoiceOver reads the slider alone: "Sleep Timer Length, 15 minutes" (the visible row
/// above it says the same in short units).
private struct SiriSleepTimerLengthRow: View {
    @AppStorage(SiriSleepTimerLength.key) private var stored = SiriSleepTimerLength.defaultMinutes

    var body: some View {
        let minutes = SiriSleepTimerLength.normalized(Double(stored))
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Length", value: Self.text(minutes, width: .abbreviated))
                .accessibilityHidden(true)
            Slider(value: value, in: Self.bounds, step: Double(SiriSleepTimerLength.step)) {
                Text("Sleep Timer Length")
            }
            .accessibilityValue(Self.text(minutes, width: .wide))
        }
    }

    private static let bounds =
        Double(SiriSleepTimerLength.range.lowerBound)...Double(SiriSleepTimerLength.range.upperBound)

    /// The slider's value, on the grid as it is stored.
    private var value: Binding<Double> {
        Binding {
            Double(SiriSleepTimerLength.normalized(Double(stored)))
        } set: { newValue in
            let minutes = SiriSleepTimerLength.normalized(newValue)
            if minutes != stored { stored = minutes }
        }
    }

    /// "15 min" on screen, "15 minutes" for VoiceOver, in the app's language.
    private static func text(_ minutes: Int, width: Duration.UnitsFormatStyle.UnitWidth) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes], width: width))
    }
}
