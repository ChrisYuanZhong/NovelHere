import AppIntents
import SwiftUI

@main
struct NovelHereApp: App {
    @State private var countedForegroundLaunch = false
    @State private var model: AppModel
    /// Names the scene delegate that receives the Home Screen icon's actions (decision 78).
    @UIApplicationDelegateAdaptor(NovelHereAppDelegate.self) private var appDelegate
    /// Tapped download notifications open 听书 (design-3 §5.7); kept for the app's life,
    /// since the notification center holds its delegate weakly.
    private let notificationRouter: DownloadNotificationRouter
    @Environment(\.scenePhase) private var scenePhase

    /// The model, its system adapters and the launch start here, before any window (PLAN 7:
    /// a background launch by a remote command has none), App Intents get the way to the
    /// launched facade (`ServicesProvider`, PLAN 8), and the notification delegate is set.
    init() {
        OCRBackground.register()
        let model = AppModel()
        model.start()
        _model = State(initialValue: model)
        // Before the launch ends, so a tap that launched the app reaches it too.
        notificationRouter = DownloadNotificationRouter(model: model)
        notificationRouter.install()
        // Before any scene connects, so an action that launched the app reaches it.
        HomeScreenActionRouter.model = model
        let provider = ServicesProvider(model: model)
        AppDependencyManager.shared.add(dependency: provider)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                // "Open in NovelHere" from Files, the share sheet or AirDrop (the document
                // types in Info.plist).
                .onOpenURL { url in
                    Task { await model.importBook(at: url) }
                }
        }
        // From the phase the app starts in: a launch into the background (a remote command,
        // later an intent or a background task) starts there and changes nothing.
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Count the first foreground activation of this process, excluding background-only launches.
            if phase == .active && !countedForegroundLaunch {
                countedForegroundLaunch = true
                ReviewPolicy.current.recordLaunch(in: model.defaults)
            }
            model.scenePhaseChanged(to: phase)
        }
    }
}
