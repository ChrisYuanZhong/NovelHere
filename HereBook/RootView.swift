import SwiftUI

/// What the window shows while the facade launches, if it fails, and once it is up.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.phase {
        case .launching:
            ProgressView()
        case .failed(let error):
            LaunchFailureView(error: error)
        case .ready:
            MainTabView()
        }
    }
}
