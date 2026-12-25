import Foundation
import WidgetKit

/// The app is the sole writer. The extension reads the last confirmed player state.
struct BookControlState {
    static let kind = "com.chriszhong.NovelHere.Widgets.playPause"
    static let shared = BookControlState(file: FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: "group.com.chriszhong.NovelHere")?
        .appendingPathComponent("book-playing"))

    let file: URL?

    var isPlaying: Bool {
        guard let file else { return false }
        return (try? Data(contentsOf: file)) == Data([1])
    }

    #if !NOVELHERE_WIDGETS
    func publish(_ playing: Bool) throws {
        guard let file else { throw CocoaError(.fileNoSuchFile) }
        try Data([playing ? 1 : 0]).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Self.reload()
    }

    static func reload() {
        ControlCenter.shared.reloadControls(ofKind: Self.kind)
    }
    #endif
}
