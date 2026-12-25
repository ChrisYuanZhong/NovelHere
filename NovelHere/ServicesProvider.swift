import Listening
import ListeningContracts

/// How code without a view reaches the launched facade: App Intents, which run in the app's
/// process, possibly on a cold launch into the background with no window (PLAN 8). Made
/// with the model in `NovelHereApp.init`, before any scene, and registered with App Intents'
/// `AppDependencyManager`, so an intent declares
/// `@Dependency private var provider: ServicesProvider` and calls `ready()`.
///
/// `ready()` waits for the launch that `NovelHereApp.init` started: it does not wait for a
/// window, the library's list or any book to be parsed (PLAN 8: "cold start does not wait
/// for library scanning or parsing").
@MainActor
final class ServicesProvider {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    /// The facade, once launched; throws the launch's failure (the app shows it in its window).
    func ready() async throws(LaunchError) -> NovelHereServices {
        try await model.ready()
    }

    /// Puts an intent's line in the diagnostics log (requests-9): at once when the facade is
    /// launched, else once the launch under way finishes, without holding up the intent. A
    /// failed launch has no log to write to.
    func record(_ diagnostic: IntentDiagnostic) {
        if let services = model.launchedServices {
            services.recordIntent(diagnostic)
        } else {
            Task { (try? await model.ready())?.recordIntent(diagnostic) }
        }
    }

    /// Publish the final state before Control Center reads it after the intent.
    func refreshBookControl(expected: Bool) {
        guard model.launchedServices != nil else { return }
        model.mirrorSnapshotNow()
        // A failed start can leave the stored value unchanged. In that case
        // request a correction to the system's optimistic toggle as well.
        if let actual = AppModel.controlIsPlaying(model.nowPlaying), actual != expected {
            BookControlState.reload()
        }
    }

    /// Shows the book in the reader once launched (the reader needs the facade): PLAN 8
    /// `OpenBook`. Reading does not change what plays (PLAN 6.11). The full player closes
    /// first: the reader's cover cannot come up over the root's sheet, and would wait behind
    /// it. A first-run or consent screen stays up, and the book opens when it is closed.
    func openReader(bookID: String) async throws(LaunchError) {
        _ = try await model.ready()
        model.isFullPlayerPresented = false
        await model.openReader(bookID: bookID)
    }
}
