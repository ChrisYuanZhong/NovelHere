import SwiftUI

/// 隐私政策 (App Store Review Guideline 5.1.1(i): the policy reachable in the app), from
/// Settings → Privacy. Written from what the app does: the developer collects nothing; the
/// book's text goes only to the server voice the user added and agreed to; keys stay in
/// the Keychain. The same text is to be published at the policy URL in App Store Connect.
struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section {
                Text("HereBook doesn't collect your data. Its developer has no server, no accounts, no analytics and no advertising, and receives nothing about you or your books.")
            }
            Section("On This Device") {
                Text("Your books, reading positions, settings and stored audio are kept on this device, and nowhere else apart from your own backups of it. The diagnostics log stays here too: it holds no book text and no keys, and leaves the device only if you share it yourself.")
            }
            Section("Server Voices") {
                Text("Only after you agree, and only when you listen with a server voice you added or download a book for offline listening, the book's text is sent to that voice's service (Microsoft Azure, or the OpenAI-compatible server you added) to be turned into speech. HereBook also gets that service's voice lists and checks your key with it. The service handles what it receives under its own terms and privacy policy.")
                Text("Your keys are kept in the Keychain on this device and are sent only to the service they belong to. You can withdraw the agreement at any time in Settings → Privacy; after that, nothing is sent.")
            }
            Section {
                Text("On-device voices, Siri and the downloadable Chinese fonts are provided by iOS, under Apple's privacy policy. If you share analytics with app developers in iOS Settings, Apple may pass crash reports on to the developer.")
            } header: {
                Text(verbatim: "Apple")
            }
        }
        .navigationTitle("Privacy Policy")
    }
}
