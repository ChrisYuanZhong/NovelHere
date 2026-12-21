import SwiftUI

/// What the window shows while the facade launches, if it fails, and once it is up.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                ProgressView()
            case .failed(let error):
                LaunchFailureView(error: error)
            case .ready:
                MainTabView()
            }
        }
        // The window's width class, for where sheets are drawn (`SheetPlacement`).
        .onChange(of: horizontalSizeClass, initial: true) { _, width in
            SheetPlacement.shared.windowWidth = width
        }
    }
}
