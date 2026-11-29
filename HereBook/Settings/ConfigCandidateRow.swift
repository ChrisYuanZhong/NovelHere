import Listening
import SwiftUI

/// One config of an imported file on the confirmation screen (PLAN 5.1: the destination
/// host and voice), with its checkbox.
struct ConfigCandidateRow: View {
    let candidate: ConfigImportCandidate
    @Binding var isSelected: Bool

    var body: some View {
        Button {
            isSelected.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .imageScale(.large)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(candidate.name)
                    // Voice and destination host, as the import screen must show them.
                    ForEach([candidate.voice, candidate.destinationHost].compactMap(\.self), id: \.self) { detail in
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if candidate.replacesExisting {
                        Label("Replaces the saved configuration with this ID", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        // The row reads as content, not as a blue button; the checkbox keeps the accent.
        .tint(.primary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var warning: String? {
        if let reason = candidate.unsupportedReason { return reason.text }
        if !candidate.hasKey {
            return candidate.replacesExisting
                ? String(localized: "No key in the file. The saved key is kept.")
                : String(localized: "No key in the file.")
        }
        return nil
    }
}
