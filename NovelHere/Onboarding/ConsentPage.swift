import Storage
import SwiftUI

/// The consent's content and its two answers, for the root's consent sheet (`ConsentView`)
/// and pushed by Add Voice's Next before the key is checked (PLAN 14: nothing goes to
/// Azure before the consent; design-2 §7.2 step 1), with the Privacy Policy in its bar.
struct ConsentPage: View {
    let agreeTitle: LocalizedStringKey
    /// One more line for where the page is shown ("Checking the key sends it to Microsoft
    /// Azure."); nil for none.
    var context: LocalizedStringKey?
    /// Records the consent; what follows it (the key check) is the caller's.
    let onAgree: () async throws(StorageError) -> Void
    let onDecline: () -> Void

    @State private var isAgreeing = false
    @State private var failure: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "hand.raised.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Server Voices and Your Privacy")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                CloudPrivacyText()
                if let context {
                    Text(context)
                        .fontWeight(.semibold)
                }
                if let failure {
                    FailureLabel(text: failure)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        // A bar, so the text scrolling under the buttons fades (the scroll edge effect).
        .safeAreaBarOrInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button(action: agree) {
                    Text(agreeTitle)
                        .frame(maxWidth: .infinity)
                }
                .glassProminentButtonStyle()
                .disabled(isAgreeing)
                Button(action: onDecline) {
                    Text("Not Now")
                        .frame(maxWidth: .infinity)
                }
                .glassButtonStyle()
                .disabled(isAgreeing)
            }
            .controlSize(.large)
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The whole policy before agreeing (PLAN M9; the page is always in a navigation
            // stack). Up here, not under the text: Agree takes taps a little above its
            // edge, so a link that ends up just above the buttons gave the agreement when
            // its lower half was tapped.
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    PrivacyPolicyView()
                } label: {
                    Text("Privacy Policy")
                }
            }
        }
    }

    private func agree() {
        isAgreeing = true
        failure = nil
        Task {
            defer { isAgreeing = false }
            do throws(StorageError) {
                try await onAgree()
            } catch {
                failure = error.message
                // Shown above the buttons, away from VoiceOver's focus on Agree.
                AccessibilityNotification.Announcement(error.message).post()
            }
        }
    }
}
