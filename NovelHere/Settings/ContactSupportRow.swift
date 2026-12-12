import SwiftUI
import UIKit

/// The developer's contact (PLAN M9): the one place the app names the address, for Settings'
/// Contact Support row and the privacy policy's Contact section. The public pages
/// `docs/privacy.html` and `docs/support.html` give the same address.
enum SupportContact {
    static let email = "chrisyuanzhong@outlook.com"

    /// "NovelHere Support, version 1.0 (1)": the subject of a message from Contact Support,
    /// so a reply can tell which build it is about.
    static func subject(version: String) -> String {
        "NovelHere Support, version \(version)"
    }

    /// `mailto:` the address with `subject`; nil for none.
    static func mailURL(subject: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = email
        if let subject {
            components.queryItems = [URLQueryItem(name: "subject", value: subject)]
        }
        return components.url
    }
}

/// Contact Support in Settings (PLAN M9): opens a new message to the developer in the
/// person's mail app, its subject "NovelHere Support" with the app's version and build. With
/// no app to take it (no mail account, the Simulator), an alert gives the address to copy.
struct ContactSupportRow: View {
    @Environment(\.openURL) private var openURL
    @State private var showsAddress = false

    var body: some View {
        Button {
            guard let url = SupportContact.mailURL(subject: SupportContact.subject(version: SettingsView.version)) else {
                showsAddress = true
                return
            }
            openURL(url) { accepted in
                if !accepted { showsAddress = true }
            }
        } label: {
            Label("Contact Support", systemImage: "envelope")
        }
        .alert(Text("Contact Support"), isPresented: $showsAddress) {
            Button("Copy Address") {
                UIPasteboard.general.string = SupportContact.email
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Write to \(SupportContact.email).", comment: "Contact Support when no mail app can open the message: the developer's address follows.")
        }
    }
}
