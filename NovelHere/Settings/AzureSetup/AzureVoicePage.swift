import Listening
import SwiftUI
import TTSConfig
import TTSControl

/// The setup's page 2 (design-2 §7.5): the voice (chosen by language and region), Play
/// Sample, and Advanced. Next goes to the name.
struct AzureVoicePage: View {
    @Bindable var setup: AzureSetupModel
    @Environment(AppModel.self) private var model
    @State private var showsPicker = false

    var body: some View {
        Form {
            Section {
                Button {
                    showsPicker = true
                } label: {
                    AzureVoiceRowLabel(name: setup.voice.map { AzureSetupText.voiceName($0) })
                }
                .tint(.primary)
                .disabled(setup.catalog == nil)
            } footer: {
                // No stack around nothing: an empty one takes a footer's height.
                if setup.voice?.isFixedSpeed == true || setup.optionsWereReset {
                    VStack(alignment: .leading, spacing: 4) {
                        if setup.voice?.isFixedSpeed == true {
                            Text("This voice can't change speed or pitch.")
                        }
                        if setup.optionsWereReset {
                            Text("Some options were reset for this voice.")
                        }
                    }
                }
            }

            AzureSampleSection(
                isAvailable: setup.sampleText != nil, isPlaying: setup.sample.player.isPlaying,
                isLoading: setup.sample.isLoading, failure: setup.sample.failure,
                characters: setup.sampleCharacters(model), hasMonthlyAllowance: setup.options.tier.mayHaveMonthlyQuota
            ) {
                setup.toggleSample(model)
            }

            Section {
                NavigationLink("Advanced") {
                    AzureAdvancedOptionsView(
                        voice: setup.voice, isFixedSpeed: setup.voice?.isFixedSpeed == true, values: setup.options,
                        laterSizeNote: nil
                    ) { change in
                        setup.options.apply(change)
                    }
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Next") {
                    setup.sample.stop()
                    setup.showsNamePage = true
                }
                .glassProminentButtonStyle()
                .disabled(setup.voice == nil)
            }
        }
        .navigationDestination(isPresented: $showsPicker) {
            if let catalog = setup.catalog {
                AzureVoicePicker(catalog: catalog, selected: setup.voice?.shortName) { voice in
                    setup.choose(voice)
                }
            }
        }
        .navigationDestination(isPresented: $setup.showsNamePage) {
            AzureNamePage(setup: setup)
        }
        // Leaving the page (the picker, Advanced, the name, back) stops a sample.
        .onDisappear { setup.sample.stop() }
        .stopsSampleWhenBookPlays { setup.sample.stop() }
    }
}

/// The Voice row: "Voice" and the voice's name, with a disclosure chevron (it pushes the
/// picker).
struct AzureVoiceRowLabel: View {
    let name: String?

    var body: some View {
        LabeledContent("Voice") {
            HStack(spacing: 6) {
                if let name {
                    Text(verbatim: name)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(.rect)
    }
}

/// Play Sample (试听) with its footnote (design-2 §7.5): one request, only when tapped;
/// tapping again stops it. Disabled when the voice has no sample in its language.
struct AzureSampleSection: View {
    let isAvailable: Bool
    let isPlaying: Bool
    let isLoading: Bool
    let failure: String?
    let characters: Int?
    /// The voice's key has a monthly allowance: the footer says the sample uses part of
    /// it. False for a paid (S0) Azure key, which has none (owner question 26).
    var hasMonthlyAllowance = true
    let toggle: () -> Void

    var body: some View {
        Section {
            Button(action: toggle) {
                HStack {
                    Label {
                        // While it plays the button stops it, and says so.
                        if isPlaying {
                            Text("Stop Sample", comment: "Voice setup and editor: the Play Sample button while the sample plays; a tap stops it (停止试听).")
                        } else {
                            Text("Play Sample")
                        }
                    } icon: {
                        Image(systemName: isPlaying ? "stop.circle" : "play.circle")
                    }
                    Spacer(minLength: 0)
                    if isLoading { ProgressView() }
                }
            }
            .disabled(!isAvailable)
            .accessibilityValue(isPlaying ? Text("Playing") : Text(verbatim: ""))
            // A sample that failed (offline, a rejected key, the limit) is said, not only shown
            // in the footer, as the key check's failure is.
            .onChange(of: failure) { _, failure in
                if let failure { AccessibilityNotification.Announcement(failure).post() }
            }
        } footer: {
            if let failure {
                FailureLabel(text: failure)
            } else if isAvailable, let characters {
                if hasMonthlyAllowance {
                    Text("Uses about \(characters) characters of your monthly allowance.")
                } else {
                    Text("Uses about \(characters) characters.", comment: "Footnote under Play Sample for a voice whose key has no monthly allowance (a paid Azure key): the characters one sample counts.")
                }
            }
        }
    }
}
