import SwiftUI

/// One row of Add Voice's provider list (requests-4 decision 26, plan amendment 1, decision
/// 96): the provider's name, its symbol, one line about it, and the setup flow it pushes.
/// Another provider is one more descriptor and one more flow.
struct CloudProviderDescriptor: Identifiable {
    /// The setup a row pushes.
    enum Flow: Hashable {
        /// design-2 §7's pages: Region and Key, Voice, Name.
        case azure
        /// Decision 96's pages: Server and Key, Model and Voice, Name.
        case openAICompatible
    }

    let id: String
    let name: LocalizedStringResource
    let systemImage: String
    let summary: LocalizedStringResource
    let flow: Flow

    static let azure = CloudProviderDescriptor(
        id: "azure", name: "Microsoft Azure", systemImage: "waveform",
        summary: LocalizedStringResource("Natural voices with your own Azure key.", comment: "Add Voice: the line under “Microsoft Azure” in the provider list."),
        flow: .azure)

    static let openAICompatible = CloudProviderDescriptor(
        id: "openai-compatible",
        name: LocalizedStringResource("OpenAI-Compatible", comment: "Add Voice: a speech server with OpenAI's speech API, one the user runs or an online service; also the title of its setup's first page. In Chinese 自定义语音服务器 (decision 124): the Chinese UI names OpenAI only in the server guide."),
        systemImage: "server.rack",
        summary: LocalizedStringResource("Your own or an online server with OpenAI's speech API.", comment: "Add Voice: the line under “OpenAI-Compatible” in the provider list: a server the user runs or an online service, either taking OpenAI's speech requests (decision 124: not OpenAI's own service, whose speech models shut down on January 6, 2027). In Chinese the interface is 标准语音接口."),
        flow: .openAICompatible)

    /// The list's rows, in order.
    static let all: [CloudProviderDescriptor] = [.azure, .openAICompatible]
}

/// Add Voice's first page: the providers, one row each (`CloudProviderDescriptor.all`).
/// A row pushes its provider's setup into the same stack.
struct CloudProviderList: View {
    var body: some View {
        List {
            Section {
                ForEach(CloudProviderDescriptor.all) { provider in
                    NavigationLink(value: provider.flow) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.name)
                                Text(provider.summary)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: provider.systemImage)
                        }
                    }
                }
            }
        }
        .navigationTitle("Add Voice")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The Add Voice sheet of 服务器语音's +, its empty state and the first-run screen
/// (decision 96): a small sheet that asks which provider, then grows to full height with
/// that provider's setup in its own stack, and shrinks again when the setup is left.
/// Swiping it down is allowed except while a check or Add runs, or while a key page shows
/// a typed key, which iOS would offer to save as a password (the pages say so). However it
/// closes, the setups' keys are cleared. The small sheet's glass shows what is under it, so its
/// presenters hide what it would sit over or cut while it is up: 服务器语音's empty state and
/// the first-run screen's buttons.
struct AddVoiceSheet: View {
    /// Cancel, or swiped away.
    let onCancel: () -> Void
    /// A voice was added.
    let onAdded: () -> Void
    @State private var path: [CloudProviderDescriptor.Flow] = []
    @State private var detent = PresentationDetent.height(0)
    /// Made when the sheet appears (a sheet's content can be built more than once).
    @State private var azureSetup: AzureSetupModel?
    @State private var openAISetup: OpenAICompatibleSetupModel?
    /// The provider list's height: two rows of two lines, the bar and the margins.
    @ScaledMetric(relativeTo: .body) private var listHeight: CGFloat = 290

    var body: some View {
        NavigationStack(path: $path) {
            CloudProviderList()
                .navigationDestination(for: CloudProviderDescriptor.Flow.self) { flow in
                    destination(flow)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel, action: onCancel)
                    }
                }
        }
        .presentationDetents([compact, .large], selection: $detent)
        .presentationDragIndicator(path.isEmpty ? .visible : .hidden)
        .onAppear {
            if detent == .height(0) { detent = compact }
            if azureSetup == nil { azureSetup = AzureSetupModel(finish: onAdded) }
            if openAISetup == nil { openAISetup = OpenAICompatibleSetupModel(finish: onAdded) }
        }
        .onChange(of: path) { old, new in
            withAnimation { detent = new.isEmpty ? compact : .large }
            // Back to the list: the setup left ends, its key goes, and a new one waits.
            if old.contains(.azure), !new.contains(.azure) {
                azureSetup?.close()
                azureSetup = AzureSetupModel(finish: onAdded)
            }
            if old.contains(.openAICompatible), !new.contains(.openAICompatible) {
                openAISetup?.close()
                openAISetup = OpenAICompatibleSetupModel(finish: onAdded)
            }
        }
        .onDisappear {
            azureSetup?.close()
            openAISetup?.close()
        }
    }

    private var compact: PresentationDetent { .height(listHeight) }

    @ViewBuilder
    private func destination(_ flow: CloudProviderDescriptor.Flow) -> some View {
        switch flow {
        case .azure:
            if let azureSetup { AzureVoiceSetupView(setup: azureSetup) }
        case .openAICompatible:
            if let openAISetup { OpenAICompatibleServerPage(setup: openAISetup) }
        }
    }
}
