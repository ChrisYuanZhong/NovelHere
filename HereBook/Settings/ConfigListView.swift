import Listening
import Storage
import SwiftUI
import TTSConfig

/// 服务器语音 (PLAN 5.4): the server voices in the user's order, the top one first. Drag to
/// reorder, swipe to remove (after a confirmation), a switch per voice, and Add Voice
/// (design-2 §7.1, requests-4 decisions 25–26): a sheet that starts with the provider list.
/// A voice opens its editor (design-2 §8), or, for a shape this build can't use, its
/// read-only details. Pushed from 设置 and from 听书's voice row, each in its own tab's
/// stack: its sheet is its own and the consent screen is the root's, so it works the same
/// in either.
struct ConfigListView: View {
    @Environment(AppModel.self) private var model
    /// The list as shown: a drag moves a row here at once, before the facade's list does.
    @State private var shown: [ConfigSummary] = []
    @State private var pending = PendingChanges()
    @State private var removal: ConfigSummary?
    /// The consent is presented from here: this list can be pushed inside the full player.
    @State private var isShowingConsent = false
    @State private var isAddingVoice = false

    var body: some View {
        List {
            if model.needsCloudConsent {
                consentSection
            }
            if !shown.isEmpty {
                Section {
                    ForEach(shown) { config in
                        NavigationLink {
                            if config.azure != nil, config.unsupportedReason == nil {
                                VoiceEditorView(configID: config.id)
                            } else if config.openAICompatible != nil, config.unsupportedReason == nil {
                                OpenAICompatibleEditorView(configID: config.id)
                            } else {
                                UnsupportedConfigView(configID: config.id)
                            }
                        } label: {
                            ConfigRow(
                                config: config, hasCloudConsent: model.cloudConsent != nil,
                                isEnabled: isEnabled(config.id))
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Remove", systemImage: "trash") { removal = config }
                                .tint(.red)
                        }
                        // Anchored to the row (a popover from it on an iPad).
                        .confirmationDialog(
                            Text("Remove “\(config.name)”?"), isPresented: isConfirmingRemoval(of: config.id),
                            titleVisibility: .visible
                        ) {
                            Button("Remove", role: .destructive) { remove(config) }
                        } message: {
                            if config.openAICompatible?.usesKey == false {
                                Text("Audio already stored stays.")
                            } else {
                                Text("Its key is deleted from this device. Audio already stored stays.")
                            }
                        }
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("The first voice is used first. The next one takes over only while one can't be used: its rate limit or quota is reached, or its key or settings are rejected.")
                }
            }
        }
        .overlay {
            if shown.isEmpty {
                // The empty state goes while Add Voice is up. Centered in the page, it sat where
                // the small sheet's top edge falls: its Add Voice stood just above the sheet's
                // grabber or its description was cut by the edge, and both showed blurred
                // through the sheet's glass; on an iPad it also peeked out beside the sheet at
                // full height. It stays in place, hidden, so the Add Voice that opened the sheet
                // is still there to take VoiceOver's focus back, and comes back as the sheet goes.
                ContentUnavailableView {
                    Label("No Server Voices", systemImage: "server.rack")
                } description: {
                    Text("Add a Microsoft Azure voice with your own key, or a voice of an OpenAI-compatible server. Until then, books are read with on-device voices.")
                } actions: {
                    Button("Add Voice") { isAddingVoice = true }
                        .buttonStyle(.glassProminent)
                }
                .opacity(isAddingVoice ? 0 : 1)
                .allowsHitTesting(!isAddingVoice)
                .accessibilityHidden(isAddingVoice)
                .animation(.default, value: isAddingVoice)
            }
        }
        .readableWidth()
        .navigationTitle("Server Voices")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !shown.isEmpty {
                    EditButton()
                }
                Button("Add Voice", systemImage: "plus") { isAddingVoice = true }
            }
        }
        .onChange(of: model.configs, initial: true) { _, configs in shown = configs }
        .sheet(isPresented: $isAddingVoice) {
            AddVoiceSheet(onCancel: { isAddingVoice = false }, onAdded: { isAddingVoice = false })
                .withAppEnvironment(model)
        }
        .saveFailureAlert($pending.failure)
    }

    /// Voices are set up but the user has not agreed: nothing is sent until they do.
    private var consentSection: some View {
        Section {
            Text("Server voices are off until you agree to send the book's text to the voices' servers.")
            Button("Review and Agree…") { isShowingConsent = true }
                .cloudConsentSheet(isPresented: $isShowingConsent)
        }
    }

    private func isEnabled(_ id: String) -> Binding<Bool> {
        pending.binding(
            "enabled." + id, stored: { model.configs.first { $0.id == id }?.isEnabled ?? false }
        ) { isEnabled in
            do throws(StorageError) {
                try await model.services.setConfigEnabled(isEnabled, id: id)
                return nil
            } catch {
                return error.message
            }
        }
    }

    private func move(from source: IndexSet, to destination: Int) {
        shown.move(fromOffsets: source, toOffset: destination)
        let order = shown.map(\.id)
        Task {
            do throws(StorageError) {
                try await model.services.reorderConfigs(order)
            } catch {
                pending.failure = error.message
                shown = model.configs
            }
        }
    }

    private func remove(_ config: ConfigSummary) {
        shown.removeAll { $0.id == config.id }
        Task {
            do throws(ConfigRemovalFailure) {
                try await model.services.removeConfig(id: config.id)
            } catch {
                pending.failure = error.message
                shown = model.configs
            }
        }
    }

    private func isConfirmingRemoval(of id: String) -> Binding<Bool> {
        Binding(get: { removal?.id == id }, set: { if !$0, removal?.id == id { removal = nil } })
    }
}
