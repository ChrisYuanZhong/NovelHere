import Listening
import ListeningCoordinator
import SwiftUI

/// The voice heard (PLAN 10 "current voice"), as a labeled row: a cloud voice with the name
/// of its configuration, or an on-device voice. 听书 and the full player each make it the
/// label of their way into 服务器语音 (requests-4 decision 29).
///
/// While a download made with another voice or speed plays, the status line "From download ·
/// Xiaoxiao 1.2×" goes under the voice (FINAL v4; design-3 §8.9). It is part of the row's
/// accessibility element; the navigation link around the row carries the "Play First"
/// action.
struct PlayerVoiceRow: View {
    let voice: VoiceInUse
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            // At accessibility sizes the voice goes under "Voice", so its name keeps the
            // row's width instead of breaking mid-word beside the label and the chevron.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Voice")
                    details(alignment: .leading)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LabeledContent {
                    details(alignment: .trailing)
                } label: {
                    Text("Voice")
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func details(alignment: HorizontalAlignment) -> some View {
        let source = PlaybackNotices.shared.source
        return VStack(alignment: alignment, spacing: 2) {
            switch voice {
            case .cloud(let configID, let name):
                Text(verbatim: name)
                if let config = model.configs.first(where: { $0.id == configID }) {
                    Text(verbatim: config.name).font(.caption)
                }
            case .onDevice(_, let name):
                Text(verbatim: name)
                Text("On-device voice").font(.caption)
            }
            if let source {
                PlayerSourceLine(source: source)
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
    }
}
