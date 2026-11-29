import Storage
import SwiftUI

/// The consent's content and its two answers, for the root's consent sheet (`ConsentView`)
/// and pushed by the config import before the first config that could reach the cloud is
/// saved (PLAN 14).
struct ConsentPage: View {
    let agreeTitle: LocalizedStringKey
    /// Records the consent; what follows it (the import) is the caller's.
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
                Text("Cloud Voices and Your Privacy")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                CloudPrivacyText()
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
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
            }
        }
    }
}
