import Foundation
import ListeningCoordinator

/// The play states a listener is told about next to the chapter title. Playing and paused
/// go without words (the play button says them); the on-device voice is named, as PLAN 6.7
/// asks for the mini player (本地语音, the name of 设置 → 本地语音). Now Playing names no
/// voice (decision 75).
enum PlayerStateText {
    /// What the on-device voice is called next to the chapter.
    static var onDeviceVoice: String { String(localized: "On-device voice") }

    /// `wait`: the chapter of the book shown that the listener waits for
    /// (`NowPlayingParts.openBookWait`). The play state is still the one of before the
    /// command, so the wait's word takes its place (`waitWord`).
    ///
    /// `saysWaiting`: loading and waiting for the network have a word
    /// (`NowPlayingParts.isWaitWorded`): not at an ordinary play or jump, whose audio is
    /// there before a word could be read.
    static func word(for state: PlayState, waitingFor wait: ChapterWait? = nil, saysWaiting: Bool = true) -> String? {
        if let wait, let word = waitWord(wait, state: state) { return word }
        return switch state {
        case .onDeviceVoice: onDeviceVoice
        case .waitingForNetwork: saysWaiting ? String(localized: "Waiting for network") : nil
        case .loading: saysWaiting ? String(localized: "Loading") : nil
        case .ended: String(localized: "Finished")
        case .idle, .paused, .playing: nil
        }
    }

    /// What a command's wait for a chapter is called (decision 121: the chapter's
    /// replacements have no time limit, so a Play may wait a long time with the play state
    /// unchanged). Loading at first, as a play that waits for audio says; once the wait is a
    /// long one, what it waits for, in the reader's own words for it. While audio is heard
    /// (the next chapter being made behind the one playing) only a long wait is worth a
    /// word.
    static func waitWord(_ wait: ChapterWait, state: PlayState = .paused) -> String? {
        if wait.isLong { return String(localized: "Applying replacements…") }
        switch state {
        case .playing, .onDeviceVoice: return nil
        case .idle, .loading, .paused, .waitingForNetwork, .ended: return String(localized: "Loading")
        }
    }

    /// The chapter's title, after the state's word when there is one.
    static func subtitle(word: String?, chapterTitle: String?) -> String? {
        let parts = [word, chapterTitle].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
