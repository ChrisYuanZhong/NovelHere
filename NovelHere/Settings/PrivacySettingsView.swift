import Listening
import Storage
import SwiftUI

/// 隐私 (PLAN 10, 14): what the cloud voice sends and to which hosts, whether the user has
/// agreed, and the agreement given or withdrawn here. Withdrawing stops new requests at
/// once (`NovelHereServices.withdrawCloudConsent`).
struct PrivacySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isChanging = false
    @State private var failure: String?

    var body: some View {
        Form {
            Section {
                CloudPrivacyText()
            }
            Section {
                NavigationLink("Privacy Policy") {
                    PrivacyPolicyView()
                }
            }
            if !hosts.isEmpty {
                Section("Sent To") {
                    ForEach(hosts, id: \.self) { host in
                        Text(host)
                    }
                }
            }
            Section {
                if let date = model.cloudConsent {
                    LabeledContent("Server Voice") {
                        Text("Allowed since \(date.formatted(date: .abbreviated, time: .omitted))")
                    }
                    Button("Withdraw Agreement", role: .destructive) {
                        change { () async throws(StorageError) in try await model.withdrawCloudConsent() }
                    }
                } else {
                    LabeledContent("Server Voice", value: String(localized: "Not allowed"))
                    Button("Agree") {
                        change { () async throws(StorageError) in try await model.giveCloudConsent() }
                    }
                }
            } footer: {
                Text("Without the agreement nothing is sent, and books are read with on-device voices.")
            }
            .disabled(isChanging)
        }
        .readableWidth()
        .navigationTitle("Privacy")
        .saveFailureAlert($failure)
    }

    /// The hosts the configs that can be used send to, each once, in the user's order.
    private var hosts: [String] {
        var seen = Set<String>()
        return model.configs
            .filter { $0.unsupportedReason == nil }
            .compactMap(\.host)
            .filter { seen.insert($0).inserted }
    }

    private func change(_ action: @escaping () async throws(StorageError) -> Void) {
        isChanging = true
        Task {
            defer { isChanging = false }
            do throws(StorageError) {
                try await action()
            } catch {
                failure = error.message
            }
        }
    }
}
