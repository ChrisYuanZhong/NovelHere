import SwiftUI

/// What the window shows while the facade launches, if it fails, and once it is up.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(AppColorScheme.key) private var colorScheme = AppColorScheme.system

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                // As empty as the launch screen before it, unless the launch takes longer (a
                // migration after an update).
                DelayedProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let error):
                LaunchFailureView(error: error)
            case .ready:
                MainTabView()
            }
        }
        .preferredColorScheme(colorScheme.colorScheme)
        // The window's width class, for where sheets are drawn (`SheetPlacement`).
        .onChange(of: horizontalSizeClass, initial: true) { _, width in
            SheetPlacement.shared.windowWidth = width
        }
    }
}
