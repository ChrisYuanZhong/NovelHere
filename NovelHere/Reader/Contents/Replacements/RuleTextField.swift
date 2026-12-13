import SwiftUI
import UIKit

/// A one-line field for a rule's Find and Replace With (decision 121), which are kept exactly
/// as typed. SwiftUI's `TextField` leaves three of the keyboard's helps on that change what
/// was typed, and has no switch for them: smart quotes and smart dashes (a typed `"` or `--`
/// becomes another character, so an expression no longer means what was typed) and smart
/// insert and delete (a paste adds or drops a space at its edges, and Find is never trimmed).
/// UIKit's field turns them off, with autocorrection, capitalization, spell checking and
/// inline predictions.
///
/// The text follows the body text size; `isMonospaced` sets it in the monospaced font, for an
/// expression. The binding takes every edit, an input method's marked letters too, as
/// SwiftUI's field does.
struct RuleTextField: UIViewRepresentable {
    /// The placeholder and VoiceOver's label.
    let title: String
    @Binding var text: String
    var isMonospaced = false
    /// Takes the keyboard when it first shows (a new rule's Find).
    var focusesWhenShown = false

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.adjustsFontForContentSizeCategory = true
        // As wide as the row gives, whatever the text's length.
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.focusesWhenShown = focusesWhenShown
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.text = $text
        // Not under an input method's marked letters: setting the text would commit them.
        if field.text != text, field.markedTextRange == nil { field.text = text }
        field.placeholder = title
        field.accessibilityLabel = title
        let font = Self.font(isMonospaced: isMonospaced)
        if field.font != font { field.font = font }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Field, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: uiView.intrinsicContentSize.height)
    }

    /// The body font, or the monospaced font at the body size, scaled with the text size.
    static func font(isMonospaced: Bool) -> UIFont {
        guard isMonospaced else { return .preferredFont(forTextStyle: .body) }
        return UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
    }

    final class Field: UITextField {
        var focusesWhenShown = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard focusesWhenShown, window != nil else { return }
            focusesWhenShown = false
            // After the pass that put it in the window: a field can't take the keyboard
            // during it.
            Task { [weak self] in self?.focusAfterTransition() }
        }

        /// Takes the keyboard once the page that holds the field has come in. Taken while
        /// the page still slides in, the keyboard's arrival lays the page out again in the
        /// middle of the push, and the slide visibly jumps back.
        private func focusAfterTransition() {
            guard let coordinator = pageTransition else {
                becomeFirstResponder()
                return
            }
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                // A push taken back (the swipe let go) leaves the field off screen.
                guard !context.isCancelled, self?.window != nil else { return }
                self?.becomeFirstResponder()
            }
        }

        /// The transition bringing in the page that holds the field, while it runs.
        private var pageTransition: (any UIViewControllerTransitionCoordinator)? {
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController { return controller.transitionCoordinator }
                responder = current.next
            }
            return nil
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        @objc func changed(_ field: UITextField) {
            let typed = field.text ?? ""
            if text.wrappedValue != typed { text.wrappedValue = typed }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}
