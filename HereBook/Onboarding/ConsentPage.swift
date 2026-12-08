import Storage
import SwiftUI

/// The consent's content and its two answers, for the root's consent sheet (`ConsentView`)
/// and pushed by Add Voice's Next before the key is checked (PLAN 14: nothing goes to
/// Azure before the consent; design-2 §7.2 step 1).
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
                    // Only the symbol is orange: the sentence keeps the text's contrast.
                    Label {
                        Text(failure)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        // A bar, so the text scrolling under the buttons fades (the scroll edge effect).
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 12) {
                Button(action: agree) {
                    Text(agreeTitle)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .disabled(isAgreeing)
                Button(action: onDecline) {
                    Text("Not Now")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .disabled(isAgreeing)
            }
            .controlSize(.large)
            .padding()
        }
        .navigationBarTitleDisplayMode(.inline)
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
