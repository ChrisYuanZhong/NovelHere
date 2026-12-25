import UIKit

/// Hands the action chosen on the Home Screen icon's menu (decision 78) to the model. The
/// system gives it to the scene: in its connection options when the choice launched the app
/// or made its window, else to `windowScene(_:performActionFor:)`. SwiftUI keeps its own
/// window; the app delegate only names this scene delegate.
@MainActor
enum HomeScreenActionRouter {
    /// Set by `NovelHereApp.init`, before any scene connects.
    static var model: AppModel?

    /// Starts the action; false for an item that is not NovelHere's (none should come).
    @discardableResult
    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = HomeScreenAction(rawValue: item.type), let model else { return false }
        Task { await model.perform(action) }
        return true
    }
}

final class NovelHereAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = HomeScreenSceneDelegate.self
        return configuration
    }

    /// The listener closed the app while the book played (a suspended app is not told).
    func applicationWillTerminate(_ application: UIApplication) {
        try? BookControlState.shared.publish(false)
    }
}

final class HomeScreenSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let item = connectionOptions.shortcutItem {
            HomeScreenActionRouter.handle(item)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(HomeScreenActionRouter.handle(shortcutItem))
    }
}
