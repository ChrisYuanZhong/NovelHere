import Listening
import ListeningCoordinator
import SwiftUI

/// The voice heard (PLAN 10 "current voice"), as a labeled row: a cloud voice with the name
/// of its configuration, or an on-device voice. Its own view so that 听书 can make it the way
/// into 语音配置 while the full player shows it plain.
///
/// While a download made with another voice or speed plays, the status line "From download ·
/// Xiaoxiao 1.2×" goes under the voice (FINAL v4; design-3 §8.9). It is part of the row's
/// accessibility element, which then carries the "Play First" action (`onPlayFirst`). In
/// 听书 the row is a navigation link's label, so the link carries the action instead and
/// passes nil here.
struct PlayerVoiceRow: View {
    let voice: VoiceInUse
    /// Opens Play First; the row's accessibility action while the status line shows.
    var onPlayFirst: (() -> Void)?
    @Environment(AppModel.self) private var model

    var body: some View {
        let source = PlaybackNotices.shared.source
        LabeledContent {
            VStack(alignment: .trailing, spacing: 2) {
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
            .multilineTextAlignment(.trailing)
        } label: {
            Text("Voice")
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if let onPlayFirst, source != nil {
                Button("Play First", action: onPlayFirst)
            }
        }
    }
}
