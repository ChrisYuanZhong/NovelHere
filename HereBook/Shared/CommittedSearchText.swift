import SwiftUI
import UIKit

extension View {
    /// Calls `action` with a search field's text (`text`, the field's binding) each time its
    /// committed text changes: never while an input method has marked text in the field. With
    /// Pinyin, typing "rizi" shows the letters marked in the field until a candidate is
    /// chosen, and the binding holds them meanwhile: a search on them found nothing (seen
    /// with 未找到“rizi”的相关结果). The field's text is searched once 日子 is chosen (or the
    /// letters are committed as they are). Typing without an input method, pasting and
    /// clearing commit at once. Not called for the text the field shows first.
    func onCommittedTextChange(of text: String, perform action: @escaping (String) -> Void) -> some View {
        modifier(CommittedTextChange(text: text, action: action))
    }
}

/// What a search runs on: a field's text once no input method composes in it (pure).
struct CommittedText: Equatable {
    /// The text committed last.
    private(set) var text: String

    init(_ text: String) {
        self.text = text
    }

    /// The field's text (marked text included, as its binding holds it), or whether an input
    /// method composes in it, changed: the text to search now when it is committed and not
    /// what was committed last, else nil.
    mutating func update(fieldText: String, isComposing: Bool) -> String? {
        guard !isComposing, fieldText != text else { return nil }
        text = fieldText
        return fieldText
    }
}

/// `onCommittedTextChange`. SwiftUI's search field tells nothing of marked text, and its
/// binding takes the marked letters as they are typed; UIKit's field has the marked range,
/// and posts a text change for every edit, marked or not, so whether an input method is
/// composing is read from the field that posted it. Both change in the same event (the
/// keyboard's edit), so the view's next update sees the text and the composing together.
/// Only the field being edited counts: in a sheet, SwiftUI keeps a second search field out
/// of the window that takes each edit's text without its marked range and posts a change
/// right after the edited field's (seen in the contents sheet's search, where "rizi" was
/// searched anyway). Another field's edits (composing there, or ending) leave this text
/// as committed.
private struct CommittedTextChange: ViewModifier {
    let action: (String) -> Void
    let text: String
    @State private var committed: CommittedText
    @State private var isComposing = false

    init(text: String, action: @escaping (String) -> Void) {
        self.text = text
        self.action = action
        _committed = State(initialValue: CommittedText(text))
    }

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidChangeNotification)) { note in
                guard let field = note.object as? UITextField, field.isEditing else { return }
                isComposing = field.markedTextRange != nil
            }
            // Editing ends with nothing marked (the input method commits or drops it).
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { _ in
                isComposing = false
            }
            .onChange(of: text) { update() }
            .onChange(of: isComposing) { update() }
    }

    private func update() {
        if let query = committed.update(fieldText: text, isComposing: isComposing) { action(query) }
    }
}
