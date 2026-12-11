import Storage
import SwiftUI

/// The consent page, presented by the view that asks for it. "Review and Agree…" and a
/// setup call that needs the consent can sit inside another sheet (the full player, or Voice
/// Configurations pushed in it), where the root's consent sheet (`AppModel.onboarding`)
/// can't appear: a view presents one sheet at a time, and the root is already presenting
/// the player. Presenting from here works in a tab, in a sheet and over the reader alike.
private struct CloudConsentSheet: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            NavigationStack {
                ConsentPage(
                    agreeTitle: "Agree",
                    onAgree: { () async throws(StorageError) in
                        try await model.giveCloudConsent()
                        isPresented = false
                    },
                    onDecline: {
                        model.declineCloudConsent()
                        isPresented = false
                    })
            }
            .withAppEnvironment(model)
        }
    }
}

extension View {
    /// Presents the cloud consent from this view while `isPresented` is true.
    func cloudConsentSheet(isPresented: Binding<Bool>) -> some View {
        modifier(CloudConsentSheet(isPresented: isPresented))
    }
}
