import ActivityKit

/// The book's Live Activity (decision 151): what the Lock Screen and the Dynamic Island show
/// of it while Play with Other Apps is on. Compiled into the app, which starts and updates
/// it, and into the widget extension, which draws it.
nonisolated struct ListeningActivityAttributes: ActivityAttributes {
    /// All of it changes: the activity stays when another book is opened.
    struct ContentState: Codable, Hashable {
        /// The book's title and the chapter's, as the book has them.
        var title: String
        var chapter: String?
        /// The book is heard, or about to be: the button pauses.
        var isPlaying: Bool
    }
}
