import SwiftUI

/// 设置 (PLAN 10): Appearance (decision 146), the screens this version has, Storage (design-3 §8.6),
/// Contact Support (PLAN M9) and the app's version.
struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            List {
                AppearanceSettingsSection()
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
                    NavigationLink {
                        SiriShortcutsView()
                    } label: {
                        Label("Siri Shortcuts", systemImage: "mic")
                    }
                }
                StorageSettingsSection()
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
                } footer: {
                    // The synthetic-voice disclosure (PLAN 14), here as in the voice picker.
                    Text("All voices in NovelHere are computer-generated, not human narrators.")
                }
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label {
                            Text("From the Developer")
                                .font(.headline)
                                .alignmentGuide(.developerTitle) { $0[.leading] }
                        } icon: {
                            Image(systemName: "heart.fill").foregroundStyle(.pink)
                        }
                        DeveloperMessage()
                            .frame(maxWidth: .infinity)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.developerTitle] }
                    .padding(.vertical, 5)
                    if let url = ReviewPolicy.current.settingsURL {
                        Link(destination: url) {
                            Label(ReviewPolicy.current.settingsTitle, systemImage: "star")
                        }
                    }
                    ContactSupportRow()
                }
                .tint(colorScheme == .dark ? Color(red: 0.47, green: 0.78, blue: 1) : .blue)
                .listRowBackground(
                    // Decorative color must stay blue even when a sheet dims the presenting view’s tint.
                    Color.blue.opacity(colorScheme == .dark ? 0.23 : 0.08)
                        .background(colorScheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .clear)
                )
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

/// UILabel supports full justification and measures the paragraph at the list row's width.
private struct DeveloperMessage: UIViewRepresentable {
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .justified
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        label.text = String(localized: "Thank you for choosing this app! It was built with a lot of care, and it’s completely free. If you have a moment, leaving a review on the App Store would mean a lot to me and help other readers discover it. I’d also love to hear any feedback or suggestions you have!", locale: context.environment.locale)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: size.height)
    }
}

private extension HorizontalAlignment {
    nonisolated enum DeveloperTitle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.leading] }
    }

    nonisolated static let developerTitle = HorizontalAlignment(DeveloperTitle.self)
}
