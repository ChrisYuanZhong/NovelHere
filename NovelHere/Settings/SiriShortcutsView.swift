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
/// the words Siri indexes after the app name (`moves(_:)`), so the page cannot show a
/// phrase Siri does not know.
struct SiriShortcutsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Keep all sections in one SwiftUI layout. A Form can resize its cells
        // separately from the disclosure, moving the label during the reveal.
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                ForEach(sections: commands) { section in
                    VStack(alignment: .leading, spacing: 8) {
                        section.header
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .accessibilityAddTraits(.isHeader)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(section.content) { row in
                                if row.id != section.content.first?.id {
                                    Divider().padding(Self.separatorEdges, 16)
                                }
                                row.padding(.horizontal, 16).padding(.vertical, 10)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // The corner radius is this page's own design choice, not a system value.
                        .background(Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 20))
                        section.footer
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                    }
                }
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .readableWidth()
        .navigationTitle("Siri Shortcuts")
    }

    /// Where a separator is inset, as in the system's lists: at both ends from iOS 26 on,
    /// before that only at its start.
    private static var separatorEdges: Edge.Set {
        if #available(iOS 26, *) { .horizontal } else { .leading }
    }

    @ViewBuilder private var commands: some View {
        let steps = model.settings.steps
        Group {
            Section("Siri Playback Controls") {
                SiriActionRow(
                    name: "Continue", systemImage: "play.fill",
                    detail: "Resumes the last audio you paused, in any app. No app name needed.",
                    phrases: ["“Hey Siri, Continue”", "“Hey Siri, Resume”", "“Hey Siri, Play”"])
                SiriActionRow(
                    name: "Pause", systemImage: "pause.fill",
                    detail: "Pauses whatever is playing on this device, including music, podcasts or your book.",
                    phrases: ["“Hey Siri, Pause”", "“Hey Siri, Pause playback”"])
            }
            Section("Current Book") {
                SiriActionRow(
                    name: "Audiobook Continue", systemImage: "play.fill",
                    detail: "Starts or resumes your current book from where you left off, even if you last played audio in another app.",
                    phrases: Self.resume)
                SiriActionRow(
                    name: "Audiobook Pause", systemImage: "pause.fill",
                    detail: "Pauses your book in NovelHere. Audio from other apps keeps playing.",
                    phrases: Self.pause)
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
                        SiriOptionRow(name: Self.title(option), phrases: Self.moves(Self.title(option)))
                    case .siriStep(let slot):
                        SiriSubItem {
                            SiriStepRow(slot: slot, distance: steps[keyPath: slot.keyPath].distance)
                        }
                    }
                }
            } footer: {
                Text("Siri's steps are for Siri only. The player's buttons, and Previous and Next, have their own in Settings → Reading Aloud → Skip Steps.", comment: "Siri Shortcuts page: footer of the Audiobook Move section (requests-9).")
            }
            Section {
                SiriActionRow(
                    name: "Audiobook Sleep Timer", systemImage: "moon.zzz",
                    detail: "Stops reading after the length below. You can also say a duration, stop at the end of the chapter or turn the timer off.",
                    phrases: Self.timer)
                SiriSleepTimerLengthRow()
                Self.options(SleepTimerOption.allCases, SleepTimerOption.caseDisplayRepresentations, Self.timers)
            }
            Section {
                SiriActionRow(
                    name: "Audiobook Speed", systemImage: "gauge.with.dots.needle.50percent",
                    detail: "Reads faster or slower, at normal speed, or at a speed from 0.5× to 2×.")
                Self.options(SpeedOption.allCases, SpeedOption.caseDisplayRepresentations) { Self.speeds($1) }
            }
            Section {
                SiriActionRow(
                    name: "Audiobook Where Am I", systemImage: "book.pages",
                    detail: "Tells you the book and chapter, how far you are, and the time left in the chapter.",
                    phrases: Self.status)
            }
            Section {
                SiriActionRow(
                    name: "Audiobook Switch Voice", systemImage: "person.wave.2",
                    detail: "Reads with the primary or the next server voice, the on-device voice, or chooses automatically.")
                Self.options(VoiceOption.allCases, VoiceOption.caseDisplayRepresentations) { Self.voices($1) }
            }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
            } footer: {
                Text("For book commands, say Audiobook or NovelHere. You can also use “Siri” instead of “Hey Siri” where supported, or create your own phrase in Shortcuts.")
            }
        }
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

    private static func options<Option: Hashable>(
        _ all: [Option], _ representations: [Option: DisplayRepresentation],
        _ phrases: @escaping (Option, String) -> [LocalizedStringResource]
    ) -> some View {
        ForEach(all, id: \.self) { option in
            if let representation = representations[option] {
                let title = String(localized: representation.title)
                SiriOptionRow(name: title, phrases: phrases(option, title))
            }
        }
    }

    // Keep each pair together. The first pair stays visible when alternatives are collapsed.
    private static let resume: [LocalizedStringResource] = [
        "“Hey Siri, Audiobook Continue”",
        "“Hey Siri, NovelHere Continue”",
        "“Hey Siri, Continue Audiobook”",
        "“Hey Siri, Continue NovelHere”",
        "“Hey Siri, Audiobook Resume”",
        "“Hey Siri, NovelHere Resume”",
        "“Hey Siri, Resume Audiobook”",
        "“Hey Siri, Resume NovelHere”",
        "“Hey Siri, Audiobook Play”",
        "“Hey Siri, NovelHere Play”",
        "“Hey Siri, Audiobook Continue Listening”",
        "“Hey Siri, NovelHere Continue Listening”",
    ]

    private static let pause: [LocalizedStringResource] = [
        "“Hey Siri, Audiobook Pause”",
        "“Hey Siri, NovelHere Pause”",
        "“Hey Siri, Pause Audiobook”",
        "“Hey Siri, Pause NovelHere”",
        "“Hey Siri, Audiobook Pause Reading”",
        "“Hey Siri, NovelHere Pause Reading”",
    ]

    static func moves(_ option: String) -> [LocalizedStringResource] {
        [
            "“Hey Siri, Audiobook \(option)”",
            "“Hey Siri, NovelHere \(option)”",
            "“Hey Siri, \(option) in Audiobook”",
            "“Hey Siri, \(option) in NovelHere”",
            "“Hey Siri, \(option) with Audiobook”",
            "“Hey Siri, \(option) with NovelHere”",
        ]
    }

    private static let timer: [LocalizedStringResource] = [
        "“Hey Siri, Audiobook Sleep Timer”",
        "“Hey Siri, NovelHere Sleep Timer”",
        "“Hey Siri, Audiobook Set a Sleep Timer”",
        "“Hey Siri, NovelHere Set a Sleep Timer”",
    ]

    /// Timer Off only as people say it: "Sleep Timer Timer Off" is registered too, but is
    /// nothing to suggest.
    private static func timers(_ timer: SleepTimerOption, _ option: String) -> [LocalizedStringResource] {
        let plain: [LocalizedStringResource] = [
            "“Hey Siri, Audiobook \(option)”",
            "“Hey Siri, NovelHere \(option)”",
        ]
        guard timer != .off else { return plain }
        return plain + [
            "“Hey Siri, Audiobook Sleep Timer \(option)”",
            "“Hey Siri, NovelHere Sleep Timer \(option)”",
            "“Hey Siri, Audiobook Stop at \(option)”",
            "“Hey Siri, NovelHere Stop at \(option)”",
            "“Hey Siri, Audiobook Set Sleep Timer to \(option)”",
            "“Hey Siri, NovelHere Set Sleep Timer to \(option)”",
        ]
    }

    private static func speeds(_ option: String) -> [LocalizedStringResource] {
        [
            "“Hey Siri, Audiobook \(option)”",
            "“Hey Siri, NovelHere \(option)”",
            "“Hey Siri, Audiobook Read \(option)”",
            "“Hey Siri, NovelHere Read \(option)”",
            "“Hey Siri, Make Audiobook \(option)”",
            "“Hey Siri, Make NovelHere \(option)”",
        ]
    }

    private static let status: [LocalizedStringResource] = [
        "“Hey Siri, Audiobook Where Am I”",
        "“Hey Siri, NovelHere Where Am I”",
        "“Hey Siri, Audiobook Status”",
        "“Hey Siri, NovelHere Status”",
        "“Hey Siri, Where Am I in Audiobook”",
        "“Hey Siri, Where Am I in NovelHere”",
        "“Hey Siri, Audiobook How Far Am I”",
        "“Hey Siri, NovelHere How Far Am I”",
    ]

    private static func voices(_ option: String) -> [LocalizedStringResource] {
        [
            "“Hey Siri, Audiobook Use \(option)”",
            "“Hey Siri, NovelHere Use \(option)”",
            "“Hey Siri, Audiobook Switch to \(option)”",
            "“Hey Siri, NovelHere Switch to \(option)”",
            "“Hey Siri, Audiobook Read With \(option)”",
            "“Hey Siri, NovelHere Read With \(option)”",
        ]
    }
}

private struct SiriPhrases: View {
    let phrases: [LocalizedStringResource]

    var body: some View {
        let visible = phrases.count <= 3 ? phrases.count : 2
        ForEach(0..<visible, id: \.self) { index in
            Text(phrases[index])
        }
        if phrases.count > visible {
            DisclosureGroup("More Phrases") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(visible..<phrases.count, id: \.self) { index in
                        Text(phrases[index])
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disclosureGroupStyle(PhraseDisclosureStyle())
        }
    }
}

/// Keep the text laid out at its full height while the bottom edge reveals it.
/// The label stays fixed and the following rows move with that edge.
private struct PhraseDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        PhraseDisclosure(configuration: configuration)
    }
}

private struct PhraseDisclosure: View {
    let configuration: DisclosureGroupStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Opened before. The phrases are made then, not with the page: the page is one layout, and
    /// the closed groups' texts, most of its texts, held the push that shows it.
    @State private var hasOpened = false

    var body: some View {
        let expanded = configuration.isExpanded
        VStack(alignment: .leading, spacing: 0) {
            Button {
                hasOpened = true
                withAnimation(reduceMotion ? nil : .easeOut(duration: expanded ? 0.18 : 0.24)) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack {
                    configuration.label
                        .font(.footnote.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
            VStack(alignment: .leading, spacing: 0) {
                if hasOpened || expanded {
                    // In place at once: the edge below reveals it.
                    configuration.content.transition(.identity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: expanded ? nil : 0, alignment: .top)
            .clipped()
            .accessibilityHidden(!expanded)
            .allowsHitTesting(expanded)
        }
    }
}

private struct SiriActionRow: View {
    let name: LocalizedStringResource
    let systemImage: String
    let detail: LocalizedStringResource
    var phrases: [LocalizedStringResource] = []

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
                SiriPhrases(phrases: phrases)
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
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
/// icon.
private struct SiriSubItem<Content: View>: View {
    @ViewBuilder let content: Content
    @ScaledMetric(relativeTo: .headline) private var iconWidth = SiriSubItemMetrics.iconWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let indent = dynamicTypeSize.isAccessibilitySize
            ? SiriSubItemMetrics.accessibilityIndent : iconWidth + SiriSubItemMetrics.iconSpacing
        content
            .padding(.leading, indent)
    }
}

/// An option and its spoken phrases, indented below the action.
private struct SiriOptionRow: View {
    let name: String
    let phrases: [LocalizedStringResource]

    var body: some View {
        SiriSubItem {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold))
                SiriPhrases(phrases: phrases)
                    .font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .accessibilityElement(children: .contain)
        }
    }
}

/// "Siri's Step  30 seconds ›", opening the step's editor. The page is no list, so the row
/// draws what a list gives a navigation link: the label color, the chevron, and a touch area
/// as wide as the row and 44 points tall.
private struct SiriStepRow: View {
    let slot: StepSlot
    let distance: String

    var body: some View {
        NavigationLink {
            StepEditorView(slot: slot)
        } label: {
            HStack(spacing: 8) {
                Text("Siri's Step", comment: "Siri Shortcuts page: the row under a pair of moves that opens Siri's own step (requests-9).")
                Spacer(minLength: 0)
                Text(distance)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            // The size of the sub-items around it.
            .font(.subheadline)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(SiriShortcutsView.siriStepLabel(slot)))
        .accessibilityValue(Text(distance))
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
