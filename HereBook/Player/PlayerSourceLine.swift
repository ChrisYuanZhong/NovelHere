import Foundation
import ListeningCoordinator
import SwiftUI

/// The status line under the voice while the audio heard is not of the current voice and
/// speed (owner, FINAL v4; design-3 §8.9; requests-6 decision 51): "From download ·
/// Xiaoxiao 1.2×" / "来自离线下载 · Xiaoxiao 1.2×", or "From short-term buffer · Xiaoxiao
/// 1×" / "来自短期缓冲 · Xiaoxiao 1×". Footnote style, secondary color. It goes as soon as the
/// current settings are heard again: there is no permanent badge.
///
/// The line is text only. The voice row's link that shows it (in 听书 and the full player)
/// carries the "Play First" accessibility action, so VoiceOver and Switch Control users can
/// always reach Play First from where the line is.
struct PlayerSourceLine: View {
    let source: PlayingSource

    var body: some View {
        Text(Self.text(for: source))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    /// "From download · Xiaoxiao 1.2×", "From short-term buffer · Xiaoxiao 1×".
    static func text(for source: PlayingSource) -> LocalizedStringResource {
        let voice = PlayerFormat.voiceName(source.label.voiceName)
        let speed = PlayerFormat.rate(source.label.speed)
        switch source {
        case .download:
            return LocalizedStringResource(
                "From download · \(voice) \(speed)",
                comment: "Status line under the voice while a download made with another voice or speed plays: the voice's name and the speed it was made at, such as “Xiaoxiao 1.2×”.")
        case .buffer:
            return LocalizedStringResource(
                "From short-term buffer · \(voice) \(speed)",
                comment: "Status line under the voice while audio buffered earlier with another voice or speed plays: the voice's name and the speed it was made at, such as “Xiaoxiao 1×”.")
        }
    }
}
