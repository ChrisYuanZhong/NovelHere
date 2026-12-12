import CoreModel
import SwiftUI
import UIKit

/// What the name alert is up for (design-2 §4.4): naming the draft before the action that
/// waits on it, or renaming a user theme.
struct ThemeNameRequest: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Save Theme: Save, Discard or Cancel, then `pending` (after Save or Discard).
        case save(pending: ThemePendingAction, base: BuiltInTheme)
        /// Rename Theme: Save or Cancel.
        case rename(id: UUID)
    }

    let id = UUID()
    let kind: Kind
    /// The text field's text when the alert comes up: the default name, or the current one.
    let name: String
}

extension View {
    /// The name alert (design-2 §4.4): a text field with the request's name, selected, and
    /// Save (the default), Discard (destructive, a draft only) and Cancel. Cancel keeps
    /// editing: the draft stays, the sheet stays open. Save gets the field's text as typed;
    /// trimming and the default for an empty name are the model's.
    func themeNameAlert(
        _ request: Binding<ThemeNameRequest?>,
        onSave: @escaping (ThemeNameRequest, String) -> Void,
        onDiscard: @escaping (ThemeNameRequest) -> Void
    ) -> some View {
        modifier(ThemeNameAlert(request: request, onSave: onSave, onDiscard: onDiscard))
    }
}

/// The alert is UIKit's (`UIKitTextAlert`, decided in the first simulator run on iOS 27: a
/// SwiftUI alert's `TextField` can't come up with its text selected). It comes up when a
/// request is set and clears the request when it goes; a request cleared from outside (the
/// sheet closing) takes the alert down.
private struct ThemeNameAlert: ViewModifier {
    @Binding var request: ThemeNameRequest?
    let onSave: (ThemeNameRequest, String) -> Void
    let onDiscard: (ThemeNameRequest) -> Void
    @State private var shown: UIAlertController?

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) {
                if let request {
                    present(request)
                } else {
                    shown?.dismiss(animated: true)
                    shown = nil
                }
            }
            .onDisappear {
                shown?.dismiss(animated: false)
                shown = nil
            }
    }

    private func present(_ request: ThemeNameRequest) {
        shown?.dismiss(animated: false)
        let done = {
            shown = nil
            if self.request?.id == request.id { self.request = nil }
        }
        var actions = [
            UIKitTextAlert.Action(title: String(localized: "Save"), style: .default, isPreferred: true) { name in
                done()
                onSave(request, name)
            }
        ]
        if case .save = request.kind {
            actions.append(
                UIKitTextAlert.Action(
                    title: String(localized: "Discard", comment: "Save Theme alert: drop the theme being made and go back to the theme it was made from (放弃)."),
                    style: .destructive
                ) { _ in
                    done()
                    onDiscard(request)
                })
        }
        actions.append(UIKitTextAlert.Action(title: String(localized: "Cancel"), style: .cancel) { _ in done() })
        shown = UIKitTextAlert.present(
            title: Self.title(of: request), message: Self.message(of: request), text: request.name,
            placeholder: String(localized: "Name"), actions: actions)
        if shown == nil { done() }
    }

    private static func title(of request: ThemeNameRequest) -> String {
        switch request.kind {
        case .rename:
            String(localized: "Rename Theme", comment: "Title of the alert that renames a user theme (重新命名主题).")
        case .save:
            String(localized: "Save Theme", comment: "Title of the alert that names a theme being made, when Done or another theme is tapped (保存主题).")
        }
    }

    private static func message(of request: ThemeNameRequest) -> String? {
        guard case .save(_, let base) = request.kind else { return nil }
        let name = ThemeSwatchRow.title(of: base)
        return String(
            localized: "Name this theme, or discard it to go back to \(name).",
            comment: "Save Theme alert's message; the built-in theme the new one is made from (为此主题命名，或放弃以回到“纸张”。).")
    }
}
