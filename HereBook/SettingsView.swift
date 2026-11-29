import SwiftUI

/// The settings screens named in the plan; each opens a placeholder for now.
nonisolated enum SettingsScreen: Hashable, Sendable {
    case voiceConfigurations, onDeviceVoices, bufferingAndOffline, stepSizes, readingRules
    case txtChapterRules, storage
    case privacy, diagnosticsLog, acknowledgements

    var title: LocalizedStringResource {
        switch self {
        case .voiceConfigurations: "Voice Configurations"
        case .onDeviceVoices: "On-device Voices"
        case .bufferingAndOffline: "Buffering & Offline"
        case .stepSizes: "Step Sizes"
        case .readingRules: "Reading Rules"
        case .txtChapterRules: "TXT Chapter Rules"
        case .storage: "Storage"
        case .privacy: "Privacy"
        case .diagnosticsLog: "Diagnostics Log"
        case .acknowledgements: "Acknowledgements"
        }
    }

    var systemImage: String {
        switch self {
        case .voiceConfigurations: "waveform"
        case .onDeviceVoices: "iphone.gen3"
        case .bufferingAndOffline: "arrow.down.circle"
        case .stepSizes: "goforward"
        case .readingRules: "text.badge.checkmark"
        case .txtChapterRules: "list.bullet.indent"
        case .storage: "internaldrive"
        case .privacy: "hand.raised"
        case .diagnosticsLog: "doc.text.magnifyingglass"
        case .acknowledgements: "heart"
        }
    }
}

struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("Listening") {
                    rows(.voiceConfigurations, .onDeviceVoices, .bufferingAndOffline, .stepSizes, .readingRules)
                }
                Section("Books") {
                    rows(.txtChapterRules, .storage)
                }
                Section("About") {
                    rows(.privacy, .diagnosticsLog, .acknowledgements)
                }
            }
            .navigationTitle("Settings")
            .navigationDestination(for: SettingsScreen.self) { screen in
                SettingsPlaceholderView(screen: screen)
            }
        }
    }

    private func rows(_ screens: SettingsScreen...) -> some View {
        ForEach(screens, id: \.self) { screen in
            NavigationLink(value: screen) {
                Label(screen.title, systemImage: screen.systemImage)
            }
        }
    }
}

#Preview {
    SettingsView()
}
