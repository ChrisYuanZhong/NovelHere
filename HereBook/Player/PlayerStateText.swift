import Foundation
import ListeningCoordinator

/// The play states a listener is told about next to the chapter title. Playing and paused
/// go without words (the play button says them); the on-device voice is named, as PLAN 6.7
/// asks for the mini player and Now Playing (本地语音, the name of 设置 → 本地语音; Now
/// Playing gets the same word through `SystemEnvironment`).
enum PlayerStateText {
    /// What the on-device voice is called next to the chapter, here and on the lock screen.
    static var onDeviceVoice: String { String(localized: "On-device voice") }

    static func word(for state: PlayState) -> String? {
        switch state {
        case .onDeviceVoice: onDeviceVoice
        case .waitingForNetwork: String(localized: "Waiting for network")
        case .loading: String(localized: "Loading")
        case .ended: String(localized: "Finished")
        case .idle, .paused, .playing: nil
        }
    }

    /// The chapter's title, after the state's word when there is one.
    static func subtitle(_ snapshot: NowPlayingSnapshot) -> String? {
        let parts = [word(for: snapshot.state), snapshot.chapterTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
