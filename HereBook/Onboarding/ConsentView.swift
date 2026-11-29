import SwiftUI

/// The consent before the first cloud request (PLAN 10, 14) as the root presents it: when
/// a usable config appears without the consent, or from 听书 and the config list. Its
/// answers go to `AppModel.giveCloudConsent()` and `declineCloudConsent()`, which also
/// close it. The config import shows the same page itself, before it saves anything.
struct ConsentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            ConsentPage(agreeTitle: "Agree", onAgree: model.giveCloudConsent, onDecline: model.declineCloudConsent)
        }
    }
}
