import SwiftUI

/// 设置 (PLAN 10): the screens this version has, in this order, Storage (design-3 §8.6), and
/// the app's version.
struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        ConfigListView()
                    } label: {
                        Label("Voice Configurations", systemImage: "cloud")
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
