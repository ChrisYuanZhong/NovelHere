import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import SwiftUI
import UIKit

/// The health half of "current voice and health" (PLAN 10) as rows, for a list section in
/// 听书 and a stack in the full player, under the voice heard (`PlayerVoiceRow`): the
/// cloud's state in plain words with the retry tap where one can help (PLAN 6.7), the
/// consent still owed, and a network iOS refuses with its reason (PLAN 6.7 rule 1: say so
/// and link to Settings).
struct PlayerCloudStatus: View {
    @Environment(AppModel.self) private var model
    /// The consent is presented from here: inside the full player the root can't present it.
    @State private var isShowingConsent = false

    var body: some View {
        let snapshot = model.nowPlaying
        let link = snapshot.link
        let awaitingConsent = model.needsCloudConsent

        HStack {
            Label(link.statusText(awaitingConsent: awaitingConsent, hasConfigs: !model.configs.isEmpty), systemImage: Self.symbol(for: link, awaitingConsent: awaitingConsent))
            Spacer(minLength: 8)
            if link.offersRetry(awaitingConsent: awaitingConsent) {
                Button("Try Again") {
                    Task { await model.services.retryCloud() }
                }
                .buttonStyle(.bordered)
            }
        }

        if awaitingConsent {
            Button("Review and Agree…") {
                isShowingConsent = true
            }
            .cloudConsentSheet(isPresented: $isShowingConsent)
        }

        if let text = link.networkUnavailableReason?.settingsText,
           let settings = URL(string: UIApplication.openSettingsURLString) {
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                Link("Open Settings", destination: settings)
            }
        }
    }

    private static func symbol(for link: LinkStatus, awaitingConsent: Bool) -> String {
        if awaitingConsent { return "icloud.slash" }
        switch link.outlook {
        case .unavailable(.audioStoreUnavailable):
            return "externaldrive.badge.exclamationmark"
        case .unavailable:
            return "icloud.slash"
        case .expected:
            switch link.state {
            case .healthy?, nil: return "checkmark.icloud"
            case .offline?: return "wifi.slash"
            case .degraded?, .recovering?: return "wifi.exclamationmark"
            default: return "exclamationmark.icloud"
            }
        }
    }
}
