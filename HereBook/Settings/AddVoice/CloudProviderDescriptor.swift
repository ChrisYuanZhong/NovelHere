import SwiftUI

/// One row of Add Voice's provider list (requests-4 decision 26, plan amendment 1): the
/// provider's name, its symbol, one line about it, and the setup flow it pushes. This
/// build has one provider, Microsoft Azure; another one (an OpenAI-compatible server,
/// design-4) is one more descriptor and one more flow.
struct CloudProviderDescriptor: Identifiable {
    /// The setup a row pushes.
    enum Flow {
        /// design-2 §7's pages: Region and Key, Voice, Name.
        case azure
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

    /// The list's rows, in order.
    static let all: [CloudProviderDescriptor] = [.azure]
}

/// Add Voice's first page: the providers, one row each (`CloudProviderDescriptor.all`).
/// A row pushes its provider's setup into the same stack.
struct CloudProviderList: View {
    let azureSetup: AzureSetupModel

    var body: some View {
        List {
            Section {
                ForEach(CloudProviderDescriptor.all) { provider in
                    NavigationLink {
                        destination(provider.flow)
                    } label: {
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

    @ViewBuilder
    private func destination(_ flow: CloudProviderDescriptor.Flow) -> some View {
        switch flow {
        case .azure: AzureVoiceSetupView(setup: azureSetup)
        }
    }
}

/// The Add Voice sheet of 语音配置's + and empty state: the provider list in a stack of its
/// own, with Cancel. Swiping it down is allowed except while a check or Add runs (the
/// pages say so). However it closes, the setup's key is cleared.
struct AddVoiceSheet: View {
    let onClose: () -> Void
    /// Made when the sheet appears (a sheet's content can be built more than once).
    @State private var setup: AzureSetupModel?

    var body: some View {
        NavigationStack {
            Group {
                if let setup {
                    CloudProviderList(azureSetup: setup)
                } else {
                    Color.clear
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: onClose)
                }
            }
        }
        .onAppear {
            if setup == nil { setup = AzureSetupModel(presentation: .sheet, finish: onClose) }
        }
        .onDisappear { setup?.close() }
    }
}
