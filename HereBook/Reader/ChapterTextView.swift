import SwiftUI

/// The reader's text view in SwiftUI. The reader model drives it directly (text, scroll,
/// highlight) rather than through view updates, as a chapter's text is set once and then
/// only scrolled and highlighted.
struct ChapterTextView: UIViewRepresentable {
    let reader: ReaderModel

    func makeUIView(context: Context) -> ReaderTextView {
        let view = ReaderTextView()
        reader.attach(view)
        return view
    }

    func updateUIView(_ view: ReaderTextView, context: Context) {}
}
