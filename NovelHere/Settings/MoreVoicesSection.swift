import SwiftUI

/// "获取更多语音" at the top of 本地语音 (PLAN 6.8): where iOS installs voices (no app can
/// install one, and no private Settings link is used), which Chinese voices to get, and
/// the Piper app, whose voices join the same system list.
struct MoreVoicesSection: View {
    /// "Piper - Neural TTS" on the App Store (PLAN 6.8, looked up 2026-11-28; its title has a
    /// hyphen, checked 2026-12-10).
    private static let piper = URL(string: "https://apps.apple.com/app/id6759636010")!

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Install more voices in the Settings app: Settings → Accessibility → Read & Speak → Voices.")
                Text("For Chinese, Li-mu and Yu-shu, or a voice marked Enhanced or Premium, sound the most natural. New voices appear here when you come back.")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Link(destination: Self.piper) {
                Label("Piper - Neural TTS on the App Store", systemImage: "arrow.up.forward.app")
            }
        } header: {
            Text("Get More Voices")
        } footer: {
            Text("Piper adds neural voices to the system. Once installed, they are listed here too.")
        }
    }
}
