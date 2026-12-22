import Listening
import ListeningContracts
import ListeningCoordinator
import Storage
import SwiftUI

/// 本地语音 (PLAN 6.8): every voice installed on the device, grouped by language, each
/// with the name iOS reports, a preview and a checkmark on the choice; "Automatic" lets
/// NovelHere choose. No quality badge. The list is read again when the app comes back to
/// the foreground, since voices are installed in the Settings app.
struct OnDeviceVoicesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// The installed voices by language, in the page's order, each with its language's
    /// name: made once per reload, not on every speed tick.
    @State private var groups: [NamedGroup]?
    @State private var previewer = VoicePreviewer()
    @State private var pending = PendingChanges()
    /// The speed row's commits (requests-6 decision 49): on release, as the player's.
    @State private var speed: PlayerSpeedEditor?
    /// A preview waiting for the book to pause: leaving the page or another tap cancels it.
    @State private var previewTask: Task<Void, Never>?
    /// The voice whose preview couldn't be played (the audio session was refused, as during
    /// a call), until the next preview.
    @State private var failedVoiceID: String?

    struct NamedGroup: Identifiable {
        let name: String
        let group: LocalVoiceGroup
        var id: LocalVoiceGroup.ID { group.id }
    }

    var body: some View {
        let chosen = chosenID
        List {
            Section {
                if let speed {
                    VoiceSpeedRow(
                        shown: speed.pump.shown, drag: { speed.drag($0, in: PlaybackRate.range) },
                        step: { speed.step(up: $0, in: PlaybackRate.range) },
                        editing: { $0 ? speed.beginDrag() : speed.endDrag() })
                }
            } footer: {
                Text("On-device voices read at this speed.")
            }
            MoreVoicesSection()
            Section {
                VoiceChoiceRow(
                    title: Text("Automatic"), isSelected: selection.wrappedValue == nil || (groups != nil && chosen == nil)
                ) {
                    selection.wrappedValue = nil
                }
            } footer: {
                Text("NovelHere picks the best installed voice for the book's language.")
            }
            if let groups {
                ForEach(groups) { named in
                    Section(named.name) {
                        ForEach(named.group.voices) { voice in
                            voiceRow(voice, isSelected: voice.id == chosen)
                        }
                    }
                }
            }
        }
        .readableWidth()
        .overlay {
            if groups == nil { ProgressView() }
        }
        .navigationTitle("On-Device Voices")
        .task { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
        .onAppear(perform: makeSpeedEditor)
        .onChange(of: model.settings.onDeviceSpeed) { _, rate in speed?.pump.adopt(rate) }
        .onDisappear {
            stopPreview()
            speed?.pump.flush()
        }
        .stopsSampleWhenBookPlays(stopPreview)
        .saveFailureAlert($pending.failure)
    }

    /// The speed's commits go to `ListeningSettings.onDeviceSpeed`; the coordinator restarts
    /// the sentence the on-device voice is speaking at the new speed.
    private func makeSpeedEditor() {
        guard speed == nil else { return }
        let binding = pending.setting(ListeningSettings.onDeviceSpeed, in: model) { $0.onDeviceSpeed }
        speed = PlayerSpeedEditor(rate: model.settings.onDeviceSpeed) { rate in binding.wrappedValue = rate }
    }

    private var selection: Binding<String?> {
        pending.setting(ListeningSettings.localVoiceID, in: model) { $0.localVoiceID }
    }

    /// The voice the checkmark is on: the pick, found again under its new identifier when
    /// the system replaced it by another tier of the voice (`LocalVoiceSelection.pick`).
    /// Nil for Automatic, and for a pick installed in no tier, for which the automatic
    /// choice reads (PLAN 6.8): Automatic is checked then, once the list is loaded.
    private var chosenID: String? {
        LocalVoiceSelection.pick(selection.wrappedValue, in: groups?.flatMap(\.group.voices) ?? [])?.id
    }

    private func voiceRow(_ voice: LocalVoice, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            voiceChoice(voice, isSelected: isSelected)
            if failedVoiceID == voice.id {
                FailureLabel(text: SampleSession.couldNotPlayText)
                    .font(.footnote)
            }
        }
    }

    private func voiceChoice(_ voice: LocalVoice, isSelected: Bool) -> some View {
        VoiceChoiceRow(title: Text(voice.name), isSelected: isSelected) {
            selection.wrappedValue = voice.id
        } accessory: {
            let isSpeaking = previewer.speakingVoiceID == voice.id
            Button {
                preview(voice)
            } label: {
                // 44 points wide (into the row's spacing and inset, so nothing moves) and
                // the row's height.
                Image(systemName: isSpeaking ? "stop.circle" : "play.circle")
                    .imageScale(.large)
                    .padding(9)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                    .padding(-9)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isSpeaking ? Text("Stop Preview") : Text("Preview \(voice.name)"))
        }
    }

    /// A book that is being heard pauses first, so two voices never speak at once. The
    /// preview speaks at the on-device voice's own speed (design-2 §1.9; requests-6
    /// decision 49). The audio session is activated as for a sample (`SamplePlayer`), so the
    /// preview is heard in silent mode too.
    private func preview(_ voice: LocalVoice) {
        previewTask?.cancel()
        previewTask = nil
        failedVoiceID = nil
        if previewer.speakingVoiceID == voice.id {
            previewer.stop()
            return
        }
        let hold = SampleAudioHold(model.services)
        previewTask = Task {
            await model.pauseIfAudible()
            // Left the page, or tapped again, while the book paused.
            guard !Task.isCancelled else { return hold.end() }
            do {
                try await hold.activate()
            } catch {
                hold.end()
                guard !Task.isCancelled else { return }
                previewer.stop()
                failedVoiceID = voice.id
                // Said, not only shown, as a sample's failure is.
                AccessibilityNotification.Announcement(SampleSession.couldNotPlayText).post()
                return
            }
            guard !Task.isCancelled else { return hold.end() }
            previewer.toggle(voice, speed: speed?.pump.shown ?? model.settings.onDeviceSpeed, hold: hold)
        }
    }

    /// Stops the preview, one still waiting for the book to pause too.
    private func stopPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewer.stop()
    }

    private func reload() async {
        let fetched = await model.services.onDeviceVoices()
        groups = Self.ordered(fetched).map { NamedGroup(name: Self.name(ofLanguage: $0.language), group: $0) }
    }

    /// Chinese first (NovelHere is made for Chinese books): Mandarin in the facade's order,
    /// then Cantonese (PLAN 6.8: 中文（中国大陆）, 中文（台湾）, 粤语（香港）); then every other
    /// language by its name.
    private static func ordered(_ groups: [LocalVoiceGroup]) -> [LocalVoiceGroup] {
        let mandarin = groups.filter { isChinese($0.language) && !isCantonese($0.language) }
        let cantonese = groups.filter { isCantonese($0.language) }
        let others = groups.filter { !isChinese($0.language) && !isCantonese($0.language) }.sorted {
            name(ofLanguage: $0.language).localizedStandardCompare(name(ofLanguage: $1.language)) == .orderedAscending
        }
        return mandarin + cantonese + others
    }

    private static func isChinese(_ language: String) -> Bool {
        Locale.Language(identifier: language).languageCode == .chinese
    }

    /// iOS files Cantonese voices under zh-HK, or under yue (yue-HK, yue-Hant-HK).
    private static func isCantonese(_ language: String) -> Bool {
        let tag = Locale.Language(identifier: language)
        return tag.languageCode?.identifier == "yue" || (tag.languageCode == .chinese && tag.region?.identifier == "HK")
    }

    /// The language as the app's language names it; Cantonese as Cantonese, as Settings
    /// calls zh-HK 粤语（香港）(PLAN 6.8).
    private static func name(ofLanguage language: String) -> String {
        let named = language.caseInsensitiveCompare("zh-HK") == .orderedSame ? "yue-HK" : language
        return Locale.current.localizedString(forIdentifier: named) ?? language
    }
}

/// A row that selects one voice choice, with a checkmark when chosen and an optional
/// control at its end (the preview button).
private struct VoiceChoiceRow<Accessory: View>: View {
    let title: Text
    let isSelected: Bool
    let select: () -> Void
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            Button(action: select) {
                HStack {
                    title
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                }
                // The row's height, with nothing moved: a tap above or below the name selects.
                .padding(.vertical, 11)
                .contentShape(.rect)
                .padding(.vertical, -11)
            }
            .buttonStyle(.borderless)
            // The name reads as content, not as a blue button; the checkmark keeps the accent.
            .tint(.primary)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            accessory()
        }
    }
}

extension VoiceChoiceRow where Accessory == EmptyView {
    init(title: Text, isSelected: Bool, select: @escaping () -> Void) {
        self.init(title: title, isSelected: isSelected, select: select) { EmptyView() }
    }
}
