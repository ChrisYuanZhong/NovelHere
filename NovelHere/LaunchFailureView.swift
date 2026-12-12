import Listening
import SwiftUI

/// The facade could not launch. Retrying opens the same library again; nothing is offered
/// that would start over with an empty one (`LaunchError`).
struct LaunchFailureView: View {
    @Environment(AppModel.self) private var model
    let error: LaunchError

    var body: some View {
        ContentUnavailableView {
            Label("NovelHere Couldn't Start", systemImage: "exclamationmark.triangle")
        } description: {
            Text(error.message)
        } actions: {
            Button("Try Again") {
                model.retryLaunch()
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
