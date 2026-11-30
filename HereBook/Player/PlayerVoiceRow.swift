import Listening
import ListeningCoordinator
import SwiftUI

/// The voice heard (PLAN 10 "current voice"), as a labeled row: a cloud voice with the name
/// of its configuration, or an on-device voice. Its own view so that 听书 can make it the way
/// into 语音配置 while the full player shows it plain.
struct PlayerVoiceRow: View {
    let voice: VoiceInUse
    @Environment(AppModel.self) private var model

    var body: some View {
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
            }
            .multilineTextAlignment(.trailing)
        } label: {
            Text("Voice")
        }
    }
}
