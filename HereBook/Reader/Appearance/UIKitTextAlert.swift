import UIKit

/// A UIKit alert with one text field (`UIAlertController` with `addTextField`), presented
/// from the top-most presented controller: the fallback design-2 §4.4 names for the theme
/// name alert. On iOS 27 a SwiftUI alert's `TextField` shows, takes focus and is read on
/// Save, but ignores its `selection`, so its text can't come up selected (seen in the
/// simulator); here it does, and typing replaces it.
@MainActor
enum UIKitTextAlert {
    struct Action {
        let title: String
        let style: UIAlertAction.Style
        /// The default button (bold; Return in the field taps it).
        var isPreferred = false
        /// Gets the field's text as typed.
        let handler: (String) -> Void
    }

    /// Presents the alert with `text` in its field, selected. Nil when there is no window to
    /// present it from; else the alert, which the caller may dismiss.
    @discardableResult
    static func present(
        title: String, message: String?, text: String, placeholder: String, actions: [Action]
    ) -> UIAlertController? {
        guard let presenter = topController() else { return nil }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.placeholder = placeholder
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
            field.returnKeyType = .done
        }
        for action in actions {
            let alertAction = UIAlertAction(title: action.title, style: action.style) { [weak alert] _ in
                action.handler(alert?.textFields?.first?.text ?? "")
            }
            alert.addAction(alertAction)
            if action.isPreferred { alert.preferredAction = alertAction }
        }
        presenter.present(alert, animated: true) { [weak alert] in
            guard let field = alert?.textFields?.first else { return }
            if !field.isFirstResponder { field.becomeFirstResponder() }
            field.selectAll(nil)
        }
        return alert
    }

    /// The controller on top of the key window's: the reader's sheet over its cover.
    private static func topController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
            .flatMap(\.windows)
        var top = (windows.first { $0.isKeyWindow } ?? windows.first)?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
