import Listening
import SwiftUI
import TTSPlanning

/// The Download sheet's Estimate (design-3 §3.5): what is already downloaded, the
/// characters, the share of this month's allowance when the voice has one, the size, the
/// free space and the time, each "≈", with the warnings as plain sentences under it. It
/// informs and never blocks.
struct DownloadEstimateSection: View {
    let estimate: DownloadPlanEstimate?
    let plan: DownloadPlan
    /// The value can be downloaded; otherwise there is nothing to estimate.
    var isValid = true

    var body: some View {
        Section {
            if let estimate {
                rows(estimate.figures)
            } else if isValid {
                DelayedProgressView()
                    .frame(maxWidth: .infinity)
            } else {
                Text(verbatim: "–")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        } header: {
            Text("Estimate", comment: "Download sheet: the section of the estimate (characters, share of the month, size, time; design-3 §3.5).")
        } footer: {
            if let estimate, !estimate.figures.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(estimate.figures.warnings.enumerated()), id: \.offset) { _, warning in
                        Label {
                            Text(DownloadText.warning(warning))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rows(_ figures: DownloadEstimate) -> some View {
        if figures.alreadyDownloadedSeconds > 0 {
            LabeledContent {
                Text(DownloadText.duration(figures.alreadyDownloadedSeconds))
            } label: {
                Text("Already Downloaded", comment: "Download sheet, Estimate: listening time this voice and speed already stored in the range (design-3 §3.5).")
            }
        }
        // One row on every voice (decision 102): what its service counts, since decision 98
        // within a few percent of the text.
        LabeledContent {
            Text(DownloadText.estimated(
                DownloadText.approximately(DownloadText.count(figures.countedCharacters)), isEstimated: figures.isPaceEstimated))
        } label: {
            Text(DownloadText.charactersLabel)
        }
        if let share = figures.allowanceShare, let allowance = plan.monthlyAllowance {
            LabeledContent {
                Text(DownloadText.approximately(DownloadText.percent(share)))
            } label: {
                Text("Monthly Allowance", comment: "Download sheet, Estimate: the download's share of the key's monthly allowance (design-3 §3.5).")
                Text(DownloadText.allowanceDetail(counted: figures.countedCharacters, allowance: allowance, used: figures.usedThisMonth))
            }
        }
        LabeledContent {
            Text(DownloadText.approximately(DownloadText.bytes(figures.downloadBytes)))
        } label: {
            Text("Download Size", comment: "Download sheet, Estimate: the size of the audio to download (design-3 §3.5).")
        }
        if let free = figures.freeBytes {
            LabeledContent {
                Text(DownloadText.bytes(free))
            } label: {
                Text("Free on iPhone", comment: "Download sheet, Estimate: free space on the device (design-3 §3.5).")
            }
        }
        LabeledContent {
            // A voice of another service than Azure has no time until its own server's is
            // measured (owner question 20).
            if let seconds = figures.downloadSeconds {
                Text(DownloadText.approximately(DownloadText.duration(seconds)))
            } else {
                Text(verbatim: "–")
                    .accessibilityLabel(Text("Not measured yet", comment: "Download sheet, Estimate: what VoiceOver says for the Download Time of a voice whose server has not been timed yet (shown as a dash)."))
            }
        } label: {
            Text("Download Time", comment: "Download sheet, Estimate: how long downloading takes (design-3 §3.5).")
        }
    }
}
