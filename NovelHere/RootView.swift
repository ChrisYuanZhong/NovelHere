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
                LaunchingView()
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

/// The window while the facade launches: usually a fraction of a second, so it stays as empty
/// as the launch screen before it, and the spinner comes only when the launch takes longer (a
/// migration after an update), not as a flash at every start.
private struct LaunchingView: View {
    @State private var isSlow = false

    var body: some View {
        ProgressView()
            .opacity(isSlow ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeIn.delay(0.5), value: isSlow)
            .onAppear { isSlow = true }
    }
}
