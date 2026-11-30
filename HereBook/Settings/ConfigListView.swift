import Listening
import Storage
import SwiftUI
import UniformTypeIdentifiers

/// 语音配置 (PLAN 5.4): the cloud configs in the user's order, the top one first. Drag to
/// reorder, swipe to remove (after a confirmation), a switch per config, and the import
/// (PLAN 5.1) from a file or pasted text. Pushed from 设置 and from 听书's voice row, each in
/// its own tab's stack: its sheets are its own and the consent screen is the root's, so it
/// works the same in either.
struct ConfigListView: View {
    @Environment(AppModel.self) private var model
    /// The list as shown: a drag moves a row here at once, before the facade's list does.
    @State private var shown: [ConfigSummary] = []
    @State private var pending = PendingChanges()
    @State private var removal: ConfigSummary?
    @State private var isPickingFile = false
    @State private var isPasting = false
    @State private var picked: ParsedConfigImport?
    @State private var readFailure: String?

    var body: some View {
        List {
            if model.needsCloudConsent {
                consentSection
            }
            if !shown.isEmpty {
                Section {
                    ForEach(shown) { config in
                        NavigationLink {
                            ConfigDetailView(configID: config.id)
                        } label: {
                            ConfigRow(
                                config: config, hasCloudConsent: model.cloudConsent != nil,
                                isEnabled: isEnabled(config.id))
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Remove", systemImage: "trash") { removal = config }
                                .tint(.red)
                        }
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("The first configuration is used first. The next one takes over only while one can't be used: its rate limit or monthly allowance is reached, or its key is rejected.")
                }
            }
        }
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView {
                    Label("No Voice Configurations", systemImage: "cloud")
                } description: {
                    Text("Import the JSON of a Microsoft Azure voice configuration. Until then, books are read with on-device voices.")
                }
            }
        }
        .navigationTitle("Voice Configurations")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !shown.isEmpty {
                    EditButton()
                }
                ConfigImportMenu(pickFile: { isPickingFile = true }, paste: { isPasting = true }) {
                    Label("Import Configuration", systemImage: "plus")
                }
            }
        }
        .onChange(of: model.configs, initial: true) { _, configs in shown = configs }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.json], onCompletion: read)
        .sheet(isPresented: $isPasting) {
            NavigationStack {
                ConfigPasteView(isSheetRoot: true, onDone: { isPasting = false }, onCancel: { isPasting = false })
            }
        }
        .sheet(item: $picked) { picked in
            NavigationStack {
                ConfigImportConfirmationView(
                    preview: picked.preview, isSheetRoot: true, onDone: { self.picked = nil },
                    onCancel: { self.picked = nil })
            }
        }
        .confirmationDialog(
            removalTitle, isPresented: isConfirmingRemoval, titleVisibility: .visible, presenting: removal
        ) { config in
            Button("Remove", role: .destructive) { remove(config) }
        } message: { _ in
            Text("Its key is deleted from this device. Audio already stored stays.")
        }
        .alert(
            "Couldn't Read the Configuration", isPresented: isShowingReadFailure, presenting: readFailure
        ) { _ in
            Button("OK") {}
        } message: { text in
            Text(text)
        }
        .saveFailureAlert($pending.failure)
    }

    /// Configs are set up but the user has not agreed: nothing is sent until they do.
    private var consentSection: some View {
        Section {
            Text("Cloud voices are off until you agree to send the text being read to Microsoft Azure.")
            Button("Review and Agree…", action: model.requestCloudConsent)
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
            do throws(ConfigImportFailure) {
                try await model.services.removeConfig(id: config.id)
            } catch {
                pending.failure = error.message
                shown = model.configs
            }
        }
    }

    private func read(_ result: Result<URL, any Error>) {
        do throws(ConfigImportFailure) {
            guard case .success(let url) = result else { throw .unreadableFile }
            picked = try model.services.previewConfigImport(pickedFile: url)
        } catch {
            readFailure = error.message
        }
    }

    private var removalTitle: Text {
        Text("Remove “\(removal?.name ?? "")”?")
    }

    private var isConfirmingRemoval: Binding<Bool> {
        Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
    }

    private var isShowingReadFailure: Binding<Bool> {
        Binding(get: { readFailure != nil }, set: { if !$0 { readFailure = nil } })
    }
}
