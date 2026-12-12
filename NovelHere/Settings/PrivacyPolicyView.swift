import SwiftUI

/// 隐私政策 (App Store Review Guideline 5.1.1(i): the policy reachable in the app), from
/// Settings → Privacy and the consent page. The text is `PrivacyPolicyText`'s, the same as
/// the public page `docs/privacy.html`: a heading per section, short paragraphs, the
/// effective date at the top and the developer's address at the end.
struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section {
                Text(verbatim: PrivacyPolicyText.effectiveLine())
                    .foregroundStyle(.secondary)
            }
            ForEach(PrivacyPolicyText.sections()) { section in
                Section {
                    ForEach(section.blocks, id: \.self) { block in
                        switch block {
                        case .paragraph(let text):
                            Text(verbatim: text)
                        case .bullet(let text):
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: "•")
                                    .accessibilityHidden(true)
                                Text(verbatim: text)
                            }
                        }
                    }
                    if section.id == PrivacyPolicyText.contactSectionID, let url = SupportContact.mailURL() {
                        Link(destination: url) {
                            Text(verbatim: SupportContact.email)
                        }
                    }
                } header: {
                    Text(verbatim: section.heading)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .readableWidth()
        .navigationTitle("Privacy Policy")
    }
}
