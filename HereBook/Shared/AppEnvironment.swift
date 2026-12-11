import SwiftUI

extension View {
    /// Gives this view, the root of what a sheet, full-screen cover or popover presents,
    /// the app's environment objects itself (`AppEnvironment`). Every presentation with
    /// content of its own sets it on its root (`AppEnvironmentTests` checks).
    func withAppEnvironment(_ model: AppModel, miniPlayer: MiniPlayerExpansion? = nil) -> some View {
        modifier(AppEnvironment(model: model, miniPlayer: miniPlayer))
    }
}

/// The app's environment objects, set again on a presented root. On a Mac ("Designed for
/// iPad", macOS 27.2) the hosting controller SwiftUI makes for a sheet, cover or popover
/// did not have the presenter's environment objects when it first updated its content, so
/// any view in it that reads `AppModel` stopped the app ("No Observable object of type
/// AppModel found", in `PresentationHostingController.init`): the first-run sheet at every
/// new user's first launch, and the reader's cover. An iPhone and an iPad pass the
/// presenter's environment on, so there this sets the objects they already had.
///
/// `miniPlayer` is for content that reads the mini player's expansion (the tab bar's
/// accessory); nil leaves what the content is given as it is, rather than clearing it.
/// Alerts and confirmation dialogs need none: their buttons and text become the system's
/// alert, and run the presenter's closures.
private struct AppEnvironment: ViewModifier {
    let model: AppModel
    let miniPlayer: MiniPlayerExpansion?

    func body(content: Content) -> some View {
        if let miniPlayer {
            content.environment(model).environment(miniPlayer)
        } else {
            content.environment(model)
        }
    }
}
