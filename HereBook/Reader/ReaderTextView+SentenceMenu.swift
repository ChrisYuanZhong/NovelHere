import UIKit

// Tap and long-press on the text (PLAN 4.5 selection, first listening build): a tap shows
// or hides the reader's controls; a long-press selects the sentence under the finger and
// offers 从这里朗读 / 拷贝 in the system's edit menu (bookmarks and look-up are M4).
//
// While the menu is up the text holds still: the long-press stops the text following the
// sentence read aloud (the menu does not move with the text), and a new chapter or a jump
// closes the menu. Its actions act only on the text they were offered over.
extension ReaderTextView: UIEditMenuInteractionDelegate {
    @objc func tapped() {
        if selectedSentence != nil {
            sentenceMenu.dismissMenu()
            setSelectedSentence(nil)
            return
        }
        reader?.readerTextViewTapped(self)
    }

    @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let point = recognizer.location(in: self)
        guard let position = closestPosition(to: point),
            let sentence = reader?.readerTextView(self, sentenceAt: offset(from: beginningOfDocument, to: position))
        else { return }
        reader?.readerTextViewBeganSelecting(self)
        setSelectedSentence(sentence)
        menuText = shownText
        sentenceMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        guard let sentence = selectedSentence else { return nil }
        let text = shownText
        let readAloud = UIAction(title: String(localized: "Read from Here"), image: UIImage(systemName: "play")) {
            [weak self] _ in
            guard let self, isShowing(text: text, holding: sentence) else { return }
            reader?.readerTextView(self, readFrom: sentence.location)
        }
        let copy = UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) {
            [weak self] _ in
            guard let self, isShowing(text: text, holding: sentence) else { return }
            UIPasteboard.general.string = textStorage.attributedSubstring(from: sentence).string
        }
        return UIMenu(children: [readAloud, copy])
    }

    /// The text the menu was offered over is still the one shown, and holds the sentence.
    private func isShowing(text: Int, holding sentence: NSRange) -> Bool {
        text == shownText && sentence.location >= 0 && NSMaxRange(sentence) <= textStorage.length
    }

    /// The menu sits beside the whole sentence, not over it.
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration)
        -> CGRect
    {
        selectedSentence.flatMap(rect(of:)) ?? .null
    }

    /// The text may follow the sentence read aloud again, unless the menu went with the
    /// text it was over.
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        setSelectedSentence(nil)
        let wasOverThisText = menuText == shownText
        menuText = nil
        if wasOverThisText { reader?.readerTextViewEndedSelecting(self) }
    }
}
