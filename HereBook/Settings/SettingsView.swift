import SwiftUI

/// 设置 (PLAN 10): the screens this version has, in this order, Storage (design-3 §8.6),
/// Display on a ProMotion iPhone (decision 89), and the app's version.
struct SettingsView: View {
    /// ProMotion's 120 Hz for the app's own motion (decision 89, `FrameRate`).
    @AppStorage(FrameRate.key) private var highFrameRate = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        ConfigListView()
                    } label: {
                        Label("Server Voices", systemImage: "server.rack")
                    }
                    NavigationLink {
                        OnDeviceVoicesView()
                    } label: {
                        Label("On-Device Voices", systemImage: "iphone")
                    }
                    NavigationLink {
                        BufferSettingsView()
                    } label: {
                        Label("Buffer & Offline", systemImage: "arrow.down.circle")
                    }
                    NavigationLink {
                        ReadingAloudSettingsView()
                    } label: {
                        Label("Reading Aloud", systemImage: "text.bubble")
                    }
                }
                StorageSettingsSection()
                if FrameRate.isAvailable {
                    Section {
                        Toggle("ProMotion (120 Hz)", isOn: $highFrameRate)
                    } header: {
                        Text("Display")
                    } footer: {
                        Text("Scrolling text and the player move at up to 120 frames a second. Off, they stop at 60, which uses a little less battery.")
                    }
                }
                Section {
                    NavigationLink {
                        SiriShortcutsView()
                    } label: {
                        Label("Siri Shortcuts", systemImage: "mic")
                    }
                }
                Section {
                    NavigationLink {
                        PrivacySettingsView()
                    } label: {
                        Label("Privacy", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("Diagnostics Log", systemImage: "doc.text")
                    }
                    NavigationLink {
                        AcknowledgmentsView()
                    } label: {
                        Label("Acknowledgments", systemImage: "heart")
                    }
                }
                Section {
                    LabeledContent("Version", value: Self.version)
                }
            }
            .navigationTitle("Settings")
        }
    }

    /// "1.0 (1)": the marketing version and the build number from the bundle.
    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
