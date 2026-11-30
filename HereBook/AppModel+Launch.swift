import Foundation
import Listening
import ListeningCoordinator
import SwiftUI

// Before and after the launch, and the scene's phase handed to the facade (PLAN 7).
extension AppModel {
    /// What must be in place before `HereBookServices` launches: in debug simulator builds,
    /// the spend guard of the live Azure runs and the planning caps (`DebugListening`).
    func prepareBeforeLaunch() {
        #if DEBUG && targetEnvironment(simulator)
            DebugListening.prepareBeforeLaunch(defaults)
        #endif
    }

    /// What follows a successful launch: the scene's state, files handed over meanwhile,
    /// and in debug builds the automation of the launch arguments.
    func launched() async {
        if isInBackground { send(.enteredBackground) }
        let waiting = pendingImports
        pendingImports = []
        for url in waiting { await importBook(at: url) }
        #if DEBUG
            await runDebugLaunch(services)
        #endif
    }

    /// The scene went to the background or came back (PLAN 7: the coordinator notes a
    /// possible suspension; the diagnostics log is written out).
    func scenePhaseChanged(to scenePhase: ScenePhase) {
        switch scenePhase {
        case .background where !isInBackground:
            isInBackground = true
            send(.enteredBackground)
        case .active where isInBackground:
            isInBackground = false
            send(.enteredForeground)
        default:
            break
        }
    }

    /// Hands a lifecycle event to the facade after the ones before it. Before the launch it
    /// is dropped; `launched()` sends the background state the scene is in.
    private func send(_ event: SystemEvent) {
        guard let services = launchedServices else { return }
        let previous = lastLifecycleEvent
        lastLifecycleEvent = Task {
            await previous?.value
            await services.handle(event)
        }
    }
}
