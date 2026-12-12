import SwiftUI

/// 设置 (PLAN 10): the screens this version has, in this order, Storage (design-3 §8.6),
/// Contact Support (PLAN M9) and the app's version.
struct SettingsView: View {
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
                        Label("On-Device Voices", systemImage: Self.deviceSymbol)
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
                    ContactSupportRow()
                }
                Section {
                    LabeledContent("Version", value: Self.version)
                } footer: {
                    // The synthetic-voice disclosure (PLAN 14), here as in the voice picker.
                    Text("All voices in NovelHere are computer-generated, not human narrators.")
                }
            }
            .navigationTitle("Settings")
            .readableWidth()
        }
    }

    /// The device the on-device voices are on: an iPad on an iPad.
    private static var deviceSymbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    /// "1.0 (1)": the marketing version and the build number from the bundle; also in
    /// Contact Support's subject.
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
