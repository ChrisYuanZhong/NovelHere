import CoreModel
import Listening
import Storage
import SwiftUI
import TTSControl

/// One cloud config (PLAN 5.3, 6.2): what it is (read-only), whether it is used, the key's
/// pricing tier, and 每次请求字数.
struct ConfigDetailView: View {
    let configID: String

    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()
    /// The request size while the stepper moves; saved once it rests.
    @State private var draftSize: Int?

    var body: some View {
        if let config {
            form(config)
                .navigationTitle(config.name)
                .navigationBarTitleDisplayMode(.inline)
                .task(id: draftSize) { await saveDraftSize() }
                .saveFailureAlert($pending.failure)
        } else {
            ContentUnavailableView("This Configuration Was Removed", systemImage: "cloud")
        }
    }

    private var config: ConfigSummary? {
        model.configs.first { $0.id == configID }
    }

    private func form(_ config: ConfigSummary) -> some View {
        Form {
            Section {
                LabeledContent("Name", value: config.name)
                LabeledContent("Voice", value: config.voice ?? "–")
                LabeledContent("Host", value: config.host ?? "–")
                if let status = config.statusText(hasCloudConsent: model.cloudConsent != nil) {
                    LabeledContent("Status", value: status)
                }
            } footer: {
                if let warning = config.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                Toggle("Use This Configuration", isOn: isEnabled)
            }
            Section {
                Picker("Pricing Tier", selection: tier) {
                    ForEach(ConfigTier.allCases, id: \.self) { tier in
                        Text(tier.text).tag(tier)
                    }
                }
            } footer: {
                Text("Set it as the Azure portal shows it; Azure doesn't report it. On the free tier a monthly allowance can run out, and long refusals are then read as a used-up allowance.")
            }
            Section {
                Stepper(value: requestSize(config), in: RequestSize.range, step: 50) {
                    LabeledContent("Characters per Request") {
                        Text(requestSize(config).wrappedValue, format: .number)
                    }
                }
                if requestSize(config).wrappedValue != config.defaultRequestSize {
                    Button("Use the Configuration's Own Size") {
                        draftSize = nil
                        Task {
                            if let failure = await saveRequestSize(nil) { pending.failure = failure }
                        }
                    }
                }
            } footer: {
                Text("From \(RequestSize.range.lowerBound) to \(RequestSize.range.upperBound). Larger requests use less of the monthly allowance; smaller ones start sooner on a weak network. This configuration's own size is \(config.defaultRequestSize).")
            }
        }
    }

    private var isEnabled: Binding<Bool> {
        pending.binding("enabled", stored: { config?.isEnabled ?? false }) { isEnabled in
            await save { () async throws(StorageError) in
                try await model.services.setConfigEnabled(isEnabled, id: configID)
            }
        }
    }

    private var tier: Binding<ConfigTier> {
        pending.binding("tier", stored: { config?.tier ?? .unknown }) { tier in
            await save { () async throws(StorageError) in
                try await model.services.setConfigTier(tier, id: configID)
            }
        }
    }

    private func requestSize(_ config: ConfigSummary) -> Binding<Int> {
        Binding(get: { draftSize ?? config.requestSize }, set: { draftSize = $0 })
    }

    /// Writes the stepper's value once it has rested for half a second, so a run of taps
    /// is one write and the last value wins.
    private func saveDraftSize() async {
        guard let size = draftSize, size != config?.requestSize else { return }
        do {
            try await Task.sleep(for: .milliseconds(500))
        } catch {
            return
        }
        if let failure = await saveRequestSize(size) {
            pending.failure = failure
        } else {
            await PendingChanges.untilMirrored { config?.requestSize == size }
        }
        if draftSize == size { draftSize = nil }
    }

    /// Saves 每次请求字数, nil for the config's own; returns the failure's wording.
    private func saveRequestSize(_ size: Int?) async -> String? {
        await save { () async throws(StorageError) in
            try await model.services.setConfigRequestSize(size, id: configID)
        }
    }

    /// Runs one edit; returns its failure's wording, nil when it was saved.
    private func save(_ edit: () async throws(StorageError) -> Void) async -> String? {
        do throws(StorageError) {
            try await edit()
            return nil
        } catch {
            return error.message
        }
    }
}
