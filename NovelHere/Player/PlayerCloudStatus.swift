import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import SwiftUI
import UIKit

/// The health half of "current voice and health" (PLAN 10) as rows, for a list section in
/// 听书 and a stack in the full player, under the voice heard (`PlayerVoiceRow`): what
/// keeps the cloud voice from playing that the listener can act on, in plain words with the
/// retry tap where one can help (PLAN 6.7), the consent still owed, and a network iOS
/// refuses with its reason (PLAN 6.7 rule 1: say so and link to Settings). Nothing shows
/// while all is well or the network is only having trouble (decision 55: NovelHere retries
/// that itself).
struct PlayerCloudStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The consent is presented from here: inside the full player the root can't present it.
    @State private var isShowingConsent = false

    var body: some View {
        let link = model.playing.link
        let awaitingConsent = model.needsCloudConsent

        if let text = link.attentionText(awaitingConsent: awaitingConsent, hasConfigs: !model.configs.isEmpty) {
            // Under the text at accessibility sizes, where beside the button it broke in words.
            let buttonBelow = dynamicTypeSize.isAccessibilitySize
            let layout = buttonBelow ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Label(text, systemImage: Self.symbol(for: link, awaitingConsent: awaitingConsent))
                if !buttonBelow { Spacer(minLength: 8) }
                if link.offersRetry(awaitingConsent: awaitingConsent) {
                    Button("Try Again") {
                        Task { await model.services.retryCloud() }
                    }
                    .buttonStyle(.bordered)
                }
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
        // The consent owed has Privacy's hand; the rest name server voices (decision 88).
        if awaitingConsent { return "hand.raised" }
        switch link.outlook {
        case .unavailable(.audioStoreUnavailable): return "externaldrive.badge.exclamationmark"
        case .unavailable: return "server.rack"
        case .expected: return "exclamationmark.triangle"
        }
    }
}
