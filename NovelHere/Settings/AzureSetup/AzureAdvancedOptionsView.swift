import CoreModel
import Listening
import SwiftUI
import TTSConfig
import TTSControl

/// One change on the Advanced page.
enum AzureOptionChange: Equatable {
    case pitch(Int)
    case style(String?)
    case styleDegree(Double)
    case role(String?)
    case speakingLanguage(String?)
    case outputFormat(String)
    case firstRequestSize(Int)
    case laterRequestSize(Int)
    case tier(ConfigTier)
}

extension AzureOptionValues {
    mutating func apply(_ change: AzureOptionChange) {
        switch change {
        case .pitch(let percent): pitchPercent = percent
        case .style(let new):
            style = new
            if new == nil { styleDegree = 1 }
        case .styleDegree(let degree): styleDegree = degree
        case .role(let new): role = new
        case .speakingLanguage(let new): speakingLanguage = new
        case .outputFormat(let format): outputFormat = format
        case .firstRequestSize(let size): firstRequestSize = size
        case .laterRequestSize(let size): laterRequestSize = size
        case .tier(let new): tier = new
        }
    }
}

/// Advanced (高级, design-2 §7.6), for the setup's page 2 and the voice editor: pitch,
/// speaking style and its strength, role, speaking language, audio quality, the two request
/// sizes and the pricing tier, each with a one-line footer, and for a saved voice its usage
/// month's first day and Calibrate Usage (`UsageSettingsSection`). Changes go to the setup's
/// options or the editor's draft (decision 46), never straight to a saved voice. Pickers
/// apply on choice; the two sliders through a `CommitPump` (on release, or 0.8 s after a
/// change made without a drag, flushed when the page closes); the steppers once they rest
/// for half a second. Options the voice doesn't have aren't shown.
struct AzureAdvancedOptionsView: View {
    /// The voice, when its entry in the region's list is known: styles, roles and speaking
    /// languages come from it. Without it those options aren't shown.
    let voice: AzureVoiceInfo?
    /// The voice can't change speed or pitch: its list entry says so, or its name does
    /// (`AzureVoiceConfig.supportsProsody`), which holds when the list isn't known.
    let isFixedSpeed: Bool
    let values: AzureOptionValues
    /// The editor's note for a later size from the imported file: "700, from the imported
    /// file." with "Use 1,000".
    let laterSizeNote: LaterSizeNote?
    /// A saved voice (the editor): its usage settings, the day bound to the editor's draft
    /// (owner question 24). Nil in the setup.
    var usage: (configID: String, resetDay: Binding<Int>)?
    let apply: (AzureOptionChange) -> Void

    /// design-2 §7.6: Speaking Language is offered (FingerprintStorageTests passed). Set to
    /// false if Azure refuses the `lang` element (live run D).
    static let showsSpeakingLanguage = true

    struct LaterSizeNote {
        let importedSize: Int
        let useDefault: () -> Void
    }

    @State private var firstDraft: Int?
    @State private var laterDraft: Int?

    var body: some View {
        Form {
            pitchSection
            if let voice, !voice.styles.isEmpty { styleSections(voice) }
            if let voice, !voice.roles.isEmpty { roleSection(voice) }
            if Self.showsSpeakingLanguage, let voice, voice.isMultilingual { languageSection(voice) }
            qualitySection
            sizeSections
            tierSection
            if let usage {
                UsageSettingsSection(configID: usage.configID, resetDay: usage.resetDay)
            }
        }
        .readableWidth()
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: firstDraft) { await rest(firstDraft) { apply(.firstRequestSize($0)) } }
        .task(id: laterDraft) { await rest(laterDraft) { apply(.laterRequestSize($0)) } }
        .onDisappear(perform: flushDrafts)
    }

    // MARK: Sections

    /// `AzureOptionValues.pitchRange` as the slider's values.
    private static let pitchRange =
        Double(AzureOptionValues.pitchRange.lowerBound)...Double(AzureOptionValues.pitchRange.upperBound)

    private var pitchSection: some View {
        let isFixed = isFixedSpeed
        return Section {
            PumpedSlider(
                title: "Pitch", value: Double(values.pitchPercent), range: Self.pitchRange,
                step: Double(AzureOptionValues.pitchStep), neutral: 0,
                label: "pitch", format: { AzureSetupText.pitch(Int($0.rounded())) }
            ) { apply(.pitch(Int($0.rounded()))) }
            .disabled(isFixed)
            Button("Default") { apply(.pitch(0)) }
                .disabled(isFixed || values.pitchPercent == 0)
        } footer: {
            Text(isFixed ? "This voice can't change speed or pitch." : "Raises or lowers the voice. A change makes new audio.")
        }
    }

    @ViewBuilder
    private func styleSections(_ voice: AzureVoiceInfo) -> some View {
        Section {
            Picker("Speaking Style", selection: Binding(get: { values.style }, set: { apply(.style($0)) })) {
                Text("No Style").tag(String?.none)
                ForEach(voice.styles, id: \.self) { style in
                    Text(verbatim: AzureSetupText.styleName(style)).tag(Optional(style))
                }
            }
        } footer: {
            Text("Some voices can sound cheerful, sad or like a storyteller.")
        }
        if values.style != nil {
            Section {
                PumpedSlider(
                    title: "Style Strength", value: values.styleDegree, range: AzureOptionValues.styleDegreeRange,
                    step: AzureOptionValues.styleDegreeStep, neutral: 1,
                    label: "style strength", format: AzureSetupText.styleDegree
                ) { apply(.styleDegree($0)) }
            } footer: {
                Text("How strongly the style is applied.")
            }
        }
    }

    private func roleSection(_ voice: AzureVoiceInfo) -> some View {
        Section {
            Picker("Role", selection: Binding(get: { values.role }, set: { apply(.role($0)) })) {
                Text("No Role").tag(String?.none)
                ForEach(voice.roles, id: \.self) { role in
                    Text(verbatim: AzureSetupText.roleName(role)).tag(Optional(role))
                }
            }
        } footer: {
            Text("The voice imitates another age or gender.")
        }
    }

    private func languageSection(_ voice: AzureVoiceInfo) -> some View {
        Section {
            Picker(
                "Speaking Language",
                selection: Binding(get: { values.speakingLanguage }, set: { apply(.speakingLanguage($0)) })
            ) {
                Text("Automatic").tag(String?.none)
                ForEach(AppLanguageOrder(appLanguage: AzureSetupText.voiceLocale).sorted(voice.speakingLanguages), id: \.self) { language in
                    Text(verbatim: AzureSetupText.languageName(language)).tag(Optional(language))
                }
            }
        } footer: {
            Text("Multilingual voices detect the language. Choose one to make the voice always speak it.")
        }
    }

    private var qualitySection: some View {
        Section {
            Picker("Audio Quality", selection: Binding(get: { values.outputFormat }, set: { apply(.outputFormat($0)) })) {
                ForEach(AzureAudioQuality.allCases) { quality in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: quality.name)
                        Text(verbatim: quality.sizeText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .tag(quality.rawValue)
                }
                if AzureAudioQuality(format: values.outputFormat) == nil {
                    Text(verbatim: values.outputFormat).tag(values.outputFormat)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Audio Quality")
        } footer: {
            Text("Higher quality takes more storage. Changing it makes new audio for what you listen to next; audio already stored isn't used.")
        }
    }

    @ViewBuilder
    private var sizeSections: some View {
        let later = laterDraft ?? values.laterRequestSize
        let firstTop = min(FirstRequestSize.range.upperBound, later)
        let first = min(firstDraft ?? values.firstRequestSize, firstTop)
        Section {
            StepperRow(
                title: Text("First Request"),
                value: Binding(get: { first }, set: { firstDraft = $0 }),
                in: FirstRequestSize.range.lowerBound...max(firstTop, FirstRequestSize.range.lowerBound),
                step: FirstRequestSize.step, shown: Self.characters(first))
        } footer: {
            Text("The first request after you press play or jump somewhere is small, so you don't pay for much audio at a place you leave quickly, and a slow connection isn't kept busy with audio you won't hear.")
        }
        Section {
            StepperRow(
                title: Text("Later Requests"),
                value: Binding(get: { later }, set: { laterDraft = $0 }),
                in: RequestSize.range, step: RequestSize.step, shown: Self.characters(later))
            if let laterSizeNote, laterDraft == nil {
                Text("\(laterSizeNote.importedSize), from the imported file.")
                    .foregroundStyle(.secondary)
                Button("Use \(RequestSize.defaultCharacters)") { laterSizeNote.useDefault() }
            }
        } footer: {
            Text("Larger requests use less quota over time, since Azure also counts the voice settings sent with each request, and they make fewer requests (the free tier allows 20 a minute). If you often listen to only a few sentences at a time, a smaller size buys less audio you won't hear.")
        }
    }

    private var tierSection: some View {
        Section {
            Picker("Pricing Tier", selection: Binding(get: { values.tier }, set: { apply(.tier($0)) })) {
                ForEach(ConfigTier.allCases, id: \.self) { tier in
                    Text(tier.text).tag(tier)
                }
            }
        } footer: {
            Text("Set it as the Azure portal shows it; Azure doesn't report it. On the free tier a monthly allowance can run out, and long refusals are then read as a used-up allowance.")
        }
    }

    // MARK: Steppers

    /// "100 characters".
    static func characters(_ count: Int) -> String {
        String(localized: "\(count) characters", comment: "A request size on the Advanced page.")
    }

    /// Applies a stepper's value once it has rested for half a second, so a run of taps is
    /// one change.
    private func rest(_ draft: Int?, apply: (Int) -> Void) async {
        guard let draft else { return }
        do {
            try await Task.sleep(for: .milliseconds(500))
        } catch {
            return
        }
        apply(draft)
    }

    private func flushDrafts() {
        if let firstDraft, firstDraft != values.firstRequestSize { apply(.firstRequestSize(firstDraft)) }
        if let laterDraft, laterDraft != values.laterRequestSize { apply(.laterRequestSize(laterDraft)) }
        firstDraft = nil
        laterDraft = nil
    }
}

/// A slider applied on release (design-2 §1.10's `CommitPump`), with its title and value
/// above it, the fill growing from the default (`neutral`), and VoiceOver steps of `step`.
struct PumpedSlider: View {
    let title: LocalizedStringKey
    /// The value as stored.
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let neutral: Double
    /// Names the pump in DEBUG logs.
    let label: String
    let format: (Double) -> String
    let commit: (Double) -> Void

    @State private var pump: CommitPump<Double>?

    var body: some View {
        let shown = pump?.shown ?? value
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                Text(verbatim: format(shown))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Group {
                if #available(iOS 26, *) {
                    Slider(
                        value: Binding(get: { shown }, set: { pump?.change(Self.snapped($0, step: step, in: range)) }),
                        in: range,
                        // No ticks or `step:` on iOS 27 (check VP1): ticks hold the value on them,
                        // and a step draws a mark per step. The binding snaps to the grid.
                        neutralValue: neutral,
                        label: { Text(title) },
                        onEditingChanged: { editing in
                            if editing { pump?.beginEditing() } else if let pump { pump.endEditing(pump.shown) }
                        }
                    )
                } else {
                    Slider(
                        value: Binding(get: { shown }, set: { pump?.change(Self.snapped($0, step: step, in: range)) }),
                        in: range,
                        label: { Text(title) },
                        onEditingChanged: { editing in
                            if editing { pump?.beginEditing() } else if let pump { pump.endEditing(pump.shown) }
                        }
                    )
                }
            }
            .accessibilityValue(Text(verbatim: format(shown)))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: pump?.change(Self.snapped(shown + step, step: step, in: range))
                case .decrement: pump?.change(Self.snapped(shown - step, step: step, in: range))
                @unknown default: break
                }
            }
        }
        .onAppear {
            guard pump == nil else { return }
            pump = CommitPump(committed: value, label: label, commit: commit)
        }
        .onChange(of: value) { _, stored in pump?.adopt(stored) }
        .onDisappear { pump?.flush() }
    }

    /// `raw` on the slider's grid (`step` from the range's start), within the range.
    static func snapped(_ raw: Double, step: Double, in range: ClosedRange<Double>) -> Double {
        guard raw.isFinite, step > 0 else { return range.lowerBound }
        let steps = ((raw - range.lowerBound) / step).rounded()
        let value = range.lowerBound + steps * step
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        // One decimal place is enough for both sliders, and keeps 1.0 equal to 1.
        return (clamped * 10).rounded() / 10
    }
}
