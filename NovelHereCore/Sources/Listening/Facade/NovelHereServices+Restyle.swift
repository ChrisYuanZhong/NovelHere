import BookLibrary
import Foundation
import Storage

// The restyle of books imported before the book's own formatting was kept (decision 70).
extension NovelHereServices {
    /// Books whose reading and listening positions are read to order the restyle.
    nonisolated static let restyleFirstBooks = 10

    /// Where the restyle stands this launch.
    enum RestyleState: Equatable {
        /// The app has not asked for it yet.
        case notAsked
        /// Asked, with no run under way: one starts in the foreground.
        case waiting
        /// A run is under way (`restyle`).
        case running
        /// A run reached every book: nothing more this launch.
        case finished
    }

    /// Starts `BookLibrary.restyleBooks` in a task of its own at background priority: the
    /// books read or listened to most recently first, failures to the diagnostics log. The
    /// app calls it once its launch work is done and the scene's state is handed over
    /// (`AppModel.launched`). Nothing waits for it, and it holds up neither the reader nor
    /// listening: the library converts off its actor, one chapter at a time, and writes
    /// each book in one short transaction.
    ///
    /// Only while the app is in the foreground: converting a library of old books is minutes
    /// of CPU, which in the background would drain a phone that is only playing, and could
    /// get the process ended for its CPU use, playback with it. Entering the background
    /// (`handle(.enteredBackground)`) stops the run between two chapters, every book's rows
    /// whole; entering the foreground starts it again for the books not done. A launch into
    /// the background starts it at the first return to the foreground.
    ///
    /// Once per launch: a later call does nothing, and a run that reached every book is not
    /// started again. What the run did not reach is done at the next launch; the task ends
    /// with the object.
    public func restyleBooksInBackground() {
        guard restyleState == .notAsked else { return }
        restyleState = .waiting
        startRestyle()
    }

    /// The scene went to the background or came back (`handle(_:)`): a run under way stops,
    /// or one still wanted starts.
    func restyleSceneChanged(isInBackground: Bool) {
        self.isInBackground = isInBackground
        if !isInBackground {
            startRestyle()
        } else if restyleState == .running {
            restyle?.cancel()
            restyleState = .waiting
        }
    }

    /// Starts a run when one is wanted, none is under way and the app is in the foreground.
    private func startRestyle() {
        guard restyleState == .waiting, !isInBackground else { return }
        restyleState = .running
        restyleRuns += 1
        let run = restyleRuns
        let library = library
        let positions = database.positions
        let diagnostics = database.diagnostics
        restyle = Task.detached(priority: .background) { [weak self] in
            let recent = await Self.recentlyOpenedBookIDs(positions)
            let summary = await library.restyleBooks(preferring: recent, diagnostics: diagnostics)
            await self?.restyleEnded(run: run, summary: summary)
            return summary
        }
    }

    /// A run ended: unless it was stopped (which left the restyle waiting), every book was
    /// reached, even when the background came just after.
    private func restyleEnded(run: Int, summary: BookLibrary.RestyleSummary) {
        guard run == restyleRuns, !summary.wasCanceled else { return }
        restyleState = .finished
    }

    /// The books with a reading or listening position, the most recently moved first; empty
    /// when the positions cannot be read (the restyle then goes in shelf order).
    nonisolated static func recentlyOpenedBookIDs(_ positions: PositionRepository) async -> [String] {
        let reading = (try? await positions.recent(.reading, limit: restyleFirstBooks)) ?? []
        let listening = (try? await positions.recent(.listening, limit: restyleFirstBooks)) ?? []
        var seen: Set<String> = []
        return (reading + listening)
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(\.bookID)
            .filter { seen.insert($0).inserted }
    }
}
