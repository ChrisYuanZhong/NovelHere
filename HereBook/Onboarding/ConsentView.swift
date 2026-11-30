import SwiftUI

/// The consent before the first cloud request (PLAN 10, 14) as the root presents it, when
/// a usable config appears without the consent. Its answers go to
/// `AppModel.giveCloudConsent()` and `declineCloudConsent()`, which also close it. 听书, the
/// full player, the config list and the voice editor present the same page themselves
/// (`cloudConsentSheet`), and Add Voice pushes it before the key is checked.
struct ConsentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            ConsentPage(agreeTitle: "Agree", onAgree: model.giveCloudConsent, onDecline: model.declineCloudConsent)
        }
    }
}
