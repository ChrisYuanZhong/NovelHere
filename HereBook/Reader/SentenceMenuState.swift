import UIKit

/// The long-pressed selection and its sentence menu (PLAN 4.5 selection), the same over a
/// page (`PageViewController+Selection`) and over the scrolling text
/// (`ScrollReaderController+Selection`), each of which owns one and finds what a press is
/// over. A long-press selects the sentence under the finger (a second one on it, its
/// paragraph, `ReaderSelection.pressed`); its menu comes up once the finger lifts, after the
/// system has closed a menu that was up (to it the press is a touch outside it); a tap while
/// it is up closes it, and the tap the system used to close one closes nothing more. The
/// menu's going clears the selection, unless a press is making a new one; the reader's own
/// moves close it (`close`) without counting as the end of a selection, so the move decides
/// whether the text follows the voice (requests-6 decision 48).
final class SentenceMenuState: NSObject, UIEditMenuInteractionDelegate {
    /// The selection shown, its menu up or on its way.
    private(set) var selection: ReaderSelection?
    /// The menu is up and was not closed by the reader itself (a turn, a scroll, a jump).
    private(set) var isMenuUp = false
    /// To add to the view the menu sits on (the menu's points are in its coordinates).
    private(set) lazy var interaction = UIEditMenuInteraction(delegate: self)
    private var closedSelection: ClosedSelection?
    /// Counts the menus presented: only the latest one's going clears the selection.
    private var menuCount = 0
    /// Where a long-press that made a selection is, until its menu comes up.
    private var pressPoint: CGPoint?

    /// Which text a selection is over (a surface's count of the texts it has shown): a
    /// selection just closed widens, or swallows a tap, only over the same text.
    private let text: () -> Int
    /// The selection changed from the first to the second: the owner redraws them.
    private let changed: (_ old: ReaderSelection?, _ new: ReaderSelection?) -> Void
    /// The menu's contents for the selection, bound to the text it was made over.
    private let menu: (ReaderSelection) -> UIMenu?
    /// What the menu sits beside, not over: the selection's lines on screen.
    private let targetRect: (ReaderSelection) -> CGRect
    /// The user selected (the menu comes up): auto-follow leaves the text alone.
    private let began: () -> Void
    /// The menu went over the same text: the end of the user's selecting.
    private let ended: () -> Void

    init(
        text: @escaping () -> Int, changed: @escaping (_ old: ReaderSelection?, _ new: ReaderSelection?) -> Void,
        menu: @escaping (ReaderSelection) -> UIMenu?, targetRect: @escaping (ReaderSelection) -> CGRect,
        began: @escaping () -> Void, ended: @escaping () -> Void
    ) {
        self.text = text
        self.changed = changed
        self.menu = menu
        self.targetRect = targetRect
        self.began = began
        self.ended = ended
    }

    /// The selection a press on it widens: the one shown, or one whose menu closed over the
    /// same text a moment ago (`ReaderSelection.widenWindow`).
    var widened: ReaderSelection? {
        selection ?? closedSelection?.selection(over: text())
    }

    /// A long-press at `point` (in the interaction's view) selected `selected`.
    func pressBegan(selecting selected: ReaderSelection, at point: CGPoint) {
        closedSelection = nil
        began()
        setSelection(selected)
        pressPoint = point
    }

    /// The press's finger lifted: its menu comes up on the next run-loop turn.
    func pressEnded() {
        DispatchQueue.main.async { [weak self] in self?.presentMenu() }
    }

    /// The system took the press's touch (a call, Control Center, the app switcher): the
    /// selection it made goes with it, as its menu will never come.
    func pressCancelled() {
        guard pressPoint != nil else { return }
        pressPoint = nil
        setSelection(nil)
        closedSelection = nil
    }

    /// A tap while a menu is up closes it, and the tap that closed one closes nothing more.
    /// True when the tap was the menu's.
    func consumesTap() -> Bool {
        if selection != nil {
            setSelection(nil)
            interaction.dismissMenu()
            closedSelection = nil
            return true
        }
        guard closedSelection?.closedByTap(over: text()) == true else { return false }
        closedSelection = nil
        return true
    }

    /// Closes the menu for the reader's own move: not reported as the end of a selection.
    func close() {
        isMenuUp = false
        pressPoint = nil
        setSelection(nil)
        interaction.dismissMenu()
        closedSelection = nil
    }

    private func presentMenu() {
        guard let point = pressPoint else { return }
        pressPoint = nil
        guard selection != nil else { return }
        isMenuUp = true
        menuCount += 1
        interaction.presentEditMenu(with: UIEditMenuConfiguration(identifier: menuCount as NSNumber, sourcePoint: point))
    }

    private func setSelection(_ selection: ReaderSelection?) {
        let old = self.selection
        self.selection = selection
        if old != selection { changed(old, selection) }
    }

    // MARK: - UIEditMenuInteractionDelegate

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        selection.flatMap(menu)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration)
        -> CGRect
    {
        selection.map(targetRect) ?? .null
    }

    /// The text may follow the sentence read aloud again, unless the reader closed the menu
    /// itself. Only the latest menu's going clears the selection.
    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        guard (configuration.identifier as? NSNumber)?.intValue == menuCount else { return }
        // A press is making a new selection: it keeps it, and its own menu follows.
        guard pressPoint == nil else {
            isMenuUp = false
            return
        }
        if let selection { closedSelection = ClosedSelection(selection: selection, text: text(), closedAt: .now) }
        setSelection(nil)
        let wasUp = isMenuUp
        isMenuUp = false
        if wasUp { ended() }
    }
}
