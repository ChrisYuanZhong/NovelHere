import AppIntents
import Listening
import SwiftUI

/// Settings → Siri Shortcuts / Siri 快捷指令 (requests-4 decision 24): the App Shortcuts in
/// the order people use them most, each with what it does and what to say, the Siri sleep
/// timer's length under its row, and Shortcuts at the end for anyone who wants their own
/// phrase. No create buttons (the owner confirmed): App Shortcuts work as soon as NovelHere
/// is installed, and iOS has no way for an app to add a shortcut to the user's library.
///
/// Audiobook Move has a section of its own (requests-9): every option is a sub-item with its
/// phrase, the steps first (Go Back, Go Forward, Siri's step; Jump Back, Jump Forward,
/// Siri's step), then the fixed moves. A sub-item's phrase is built from the option's title,
/// the words Siri indexes after the app name (`phrase(_:)`), so the page cannot show a
/// phrase Siri does not know.
struct SiriShortcutsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let steps = model.settings.steps
        Form {
            Section {
                SiriActionRow(
                    name: "Audiobook Continue", systemImage: "play.fill",
                    detail: "Continues the book you're listening to, or else reads aloud from where you last read.",
                    phrase: "“Hey Siri, Audiobook Continue”")
                SiriActionRow(
                    name: "Audiobook Pause", systemImage: "pause.fill",
                    detail: "Pauses listening. Say “Audiobook Continue” to go on.",
                    phrase: "“Hey Siri, Audiobook Pause”")
            }
            Section {
                SiriActionRow(
                    name: "Audiobook Move", systemImage: "arrow.left.arrow.right",
                    detail: LocalizedStringResource(
                        "Moves back or forward by Siri's steps, or to the last or next sentence, paragraph or chapter.",
                        comment: "Siri Shortcuts page: what Audiobook Move does; its options follow as sub-items (requests-9)."))
                ForEach(Self.moveItems, id: \.self) { item in
                    switch item {
                    case .option(let option):
                        SiriMoveRow(name: Self.title(option), phrase: Self.phrase(option))
                    case .siriStep(let slot):
                        SiriSubItem {
                            StepSummaryRow(
                                slot: slot, steps: steps,
                                title: LocalizedStringResource(
                                    "Siri's Step",
                                    comment: "Siri Shortcuts page: the row under a pair of moves that opens Siri's own step (requests-9)."),
                                spokenTitle: Self.siriStepLabel(slot),
                                // The size of the sub-items around it.
                                font: .subheadline)
                        }
                    }
                }
            } footer: {
                Text("Siri's steps are for Siri only. The player's buttons, and Previous and Next, have their own in Settings → Reading Aloud → Skip Steps.", comment: "Siri Shortcuts page: footer of the Audiobook Move section (requests-9).")
            }
            Section {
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
                    detail: "Reads with the primary or the next server voice, the on-device voice, or chooses automatically.",
                    options: Self.options(VoiceOption.allCases, VoiceOption.caseDisplayRepresentations),
                    phrase: "“Hey Siri, Audiobook Use On-device Voice”")
            }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("These work as soon as NovelHere is installed: say “Hey Siri” (or “Siri”) and the phrase. Each phrase must include Audiobook, NovelHere or 听书, which is Apple's rule for app shortcuts. To use other words, make your own shortcut in the Shortcuts app.")
            }
        }
        .readableWidth()
        .navigationTitle("Siri Shortcuts")
    }

    /// One line of the Move section: an option, or the row of Siri's step for the pair above.
    enum MoveItem: Hashable {
        case option(NavigateOption)
        case siriStep(StepSlot)
    }

    /// The steps first, each pair followed by Siri's step for it, then the fixed moves in
    /// `NavigateOption`'s order (requests-9).
    static let moveItems: [MoveItem] = {
        let steps: [NavigateOption] = [.goBack, .goForward, .bigStepBack, .bigStepForward]
        return [.option(.goBack), .option(.goForward), .siriStep(.siriGo),
                .option(.bigStepBack), .option(.bigStepForward), .siriStep(.siriJump)]
            + NavigateOption.allCases.filter { !steps.contains($0) }.map(MoveItem.option)
    }()

    /// An option's name: its title, the words Siri hears after the app name.
    static func title(_ option: NavigateOption) -> String {
        NavigateOption.caseDisplayRepresentations[option].map { String(localized: $0.title) } ?? option.rawValue
    }

    /// What to say for one option: "Hey Siri" and the phrase the system indexes,
    /// "\(.applicationName) \(\.$move)" with the option's title (zh "${applicationName}${move}":
    /// 听书 and the title, with no space).
    static func phrase(_ option: NavigateOption) -> LocalizedStringResource {
        LocalizedStringResource(
            "“Hey Siri, Audiobook \(title(option))”",
            comment: "Siri Shortcuts page: what to say for one Audiobook Move option; %@ is the option's name as Siri hears it (“Last Paragraph” / “上一段”). zh: 听书 and the name with no space, the registered phrase “${applicationName}${move}”.")
    }

    /// VoiceOver's name for the row of Siri's step under a pair.
    static func siriStepLabel(_ slot: StepSlot) -> LocalizedStringResource {
        switch slot {
        case .buttonsJump, .siriJump:
            LocalizedStringResource(
                "Siri's step for Jump Back and Jump Forward", comment: "VoiceOver label of the Siri's Step row under Jump Back / Jump Forward.")
        case .buttonsGo, .siriGo:
            LocalizedStringResource(
                "Siri's step for Go Back and Go Forward", comment: "VoiceOver label of the Siri's Step row under Go Back / Go Forward.")
        }
    }

    /// An option list as the app's language writes it: "Faster, Slower, … or 2×", by the
    /// options' titles, which are the words Siri hears.
    private static func options<Option: Hashable>(
        _ all: [Option], _ representations: [Option: DisplayRepresentation]
    ) -> String {
        all.compactMap { option in
            representations[option].map { String(localized: $0.title) }
        }
        .formatted(.list(type: .or))
    }
}

/// One App Shortcut: its name, what it does, the options it takes, and what to say (Move's
/// phrases are on its sub-items).
private struct SiriActionRow: View {
    let name: LocalizedStringResource
    let systemImage: String
    let detail: LocalizedStringResource
    var options: String?
    var phrase: LocalizedStringResource?

    /// The icon column's width, as wide as a settings row's icon, so the names line up.
    @ScaledMetric(relativeTo: .headline) private var iconWidth = SiriSubItemMetrics.iconWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // The icon sits on the name's line, not in the middle of a tall row. At accessibility
        // sizes it goes, so the words keep the row's width.
        HStack(alignment: .firstTextBaseline, spacing: SiriSubItemMetrics.iconSpacing) {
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
                if let phrase {
                    Text(phrase)
                        .font(.subheadline.weight(.medium))
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// The parent rows' icon column, which the sub-items line up with.
private enum SiriSubItemMetrics {
    static let iconWidth: CGFloat = 28
    static let iconSpacing: CGFloat = 16
    /// The sub-items' indent at accessibility sizes, where the parents have no icon.
    static let accessibilityIndent: CGFloat = 16
}

/// A sub-item of Audiobook Move: its content starts under the parent's name (the icon column
/// and its spacing in), or a fixed indent at accessibility sizes, where the parent has no
/// icon; the separator starts at the content, which shows the nesting.
private struct SiriSubItem<Content: View>: View {
    @ViewBuilder let content: Content
    @ScaledMetric(relativeTo: .headline) private var iconWidth = SiriSubItemMetrics.iconWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let indent = dynamicTypeSize.isAccessibilitySize
            ? SiriSubItemMetrics.accessibilityIndent : iconWidth + SiriSubItemMetrics.iconSpacing
        content
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .padding(.leading, indent)
    }
}

/// One Audiobook Move option: its name, then its phrase in quotes, one size smaller than an
/// action's row and with no icon. VoiceOver reads both as one element.
private struct SiriMoveRow: View {
    let name: String
    let phrase: LocalizedStringResource

    var body: some View {
        SiriSubItem {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold))
                Text(phrase)
                    .font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The length "Audiobook Sleep Timer" runs when no length is said: a stepped system slider,
/// 5 to 60 minutes (its step ticks come with `step`), kept in `SleepTimerLength`: the app's
/// one length, which the full player's sleep timer popover shows and sets too.
/// VoiceOver reads the slider alone: "Sleep Timer Length, 15 minutes" (the visible row
/// above it says the same in short units).
private struct SiriSleepTimerLengthRow: View {
    @AppStorage(SleepTimerLength.key) private var stored = SleepTimerLength.defaultMinutes

    var body: some View {
        let minutes = SleepTimerLength.normalized(Double(stored))
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Length", value: PlayerFormat.minutes(minutes, width: .abbreviated))
                .accessibilityHidden(true)
            Slider(value: value, in: Self.bounds, step: Double(SleepTimerLength.step)) {
                Text("Sleep Timer Length")
            }
            .accessibilityValue(PlayerFormat.minutes(minutes))
            Text("The player's Sleep Timer and Sleep Timer on NovelHere's Home Screen icon use this length too.", comment: "Siri Shortcuts page: under the sleep timer length slider, the app's one length (decision 77); touching and holding the app icon offers Sleep Timer (decision 78).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private static let bounds =
        Double(SleepTimerLength.range.lowerBound)...Double(SleepTimerLength.range.upperBound)

    /// The slider's value, on the grid as it is stored.
    private var value: Binding<Double> {
        Binding {
            Double(SleepTimerLength.normalized(Double(stored)))
        } set: { newValue in
            let minutes = SleepTimerLength.normalized(newValue)
            if minutes != stored { stored = minutes }
        }
    }
}
