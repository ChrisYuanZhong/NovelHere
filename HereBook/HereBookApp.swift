import AppIntents
import SwiftUI

@main
struct HereBookApp: App {
    @State private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    /// The model, its system adapters and the launch start here, before any window (PLAN 7:
    /// a background launch by a remote command has none), and App Intents get the way to the
    /// launched facade (`ServicesProvider`, PLAN 8).
    init() {
        let model = AppModel()
        model.start()
        _model = State(initialValue: model)
        let provider = ServicesProvider(model: model)
        AppDependencyManager.shared.add(dependency: provider)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                // "Open in HereBook" from Files, the share sheet or AirDrop (Info.plist
                // document types: TXT, EPUB).
                .onOpenURL { url in
                    Task { await model.importBook(at: url) }
                }
        }
        // From the phase the app starts in: a launch into the background (a remote command,
        // later an intent or a background task) starts there and changes nothing.
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.scenePhaseChanged(to: phase)
        }
    }
}
