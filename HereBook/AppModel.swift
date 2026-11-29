import CoreModel
import Foundation
import Observation

enum AppTab: String, Hashable {
    case library, listen, settings
}

/// What the mini-player and the Listen tab show. Placeholder until the playback pipeline exists.
struct NowPlaying: Equatable {
    var bookTitle: String
    var chapterTitle: String
    var position: TextPosition
    var isPlaying: Bool
}

@Observable
final class AppModel {
    var selectedTab: AppTab
    var nowPlaying: NowPlaying?

    /// Launch arguments land in `UserDefaults`:
    /// `-HBDemoNowPlaying 1` shows placeholder playback, `-HBInitialTab listen` picks the first tab.
    init(defaults: UserDefaults = .standard) {
        selectedTab = defaults.string(forKey: "HBInitialTab").flatMap(AppTab.init(rawValue:)) ?? .library
        if defaults.bool(forKey: "HBDemoNowPlaying") {
            nowPlaying = NowPlaying(
                bookTitle: String(localized: "Demo Book"),
                chapterTitle: String(localized: "Chapter 1"),
                position: TextPosition(chapterIndex: 0),
                isPlaying: false
            )
        }
    }

    func togglePlayPause() {
        nowPlaying?.isPlaying.toggle()
    }
}
