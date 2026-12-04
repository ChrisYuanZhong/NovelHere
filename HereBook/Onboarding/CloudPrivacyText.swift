import SwiftUI

/// What the cloud voice sends and where (PLAN 14: the consent before the first cloud
/// request; Microsoft: bring your own key, synthetic voices disclosed). One wording for the
/// consent screen and the privacy settings.
struct CloudPrivacyText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("When you listen with a server voice, the text being read is sent to Microsoft Azure, using your own key and the region you chose for the voice. Azure turns it into speech and sends the audio back.")
            Text("HereBook collects nothing and has no server of its own. Your keys stay in the Keychain on this device and are sent only to Azure.")
            Text("Without your agreement, books are read with the voices on this device and nothing is sent.")
            Text("Server voices are synthetic voices made by Microsoft Azure.")
                .foregroundStyle(.secondary)
        }
    }
}
