import CoreModel
import SwiftUI

/// The reader's hardware keyboard shortcuts, listed by their titles in the iPad's shortcut
/// overlay (holding ⌘): Space plays or pauses as the bar's Play does, ⌘F opens the contents
/// at the book's search, Esc closes the book as Close (and VoiceOver's escape) does, and the
/// arrows move the text the way the page turn moves it (`ReaderSurface.keyboardMove`): ← and
/// → turn a page in Slide, Curl and None, ↑ and ↓ scroll a screen's worth in Scroll and
/// Scroll (Infinite).
///
/// Buttons no one sees or touches, there only for their shortcuts. All are off while a sheet
/// is up over the reader (the contents' search field, the player), so a key typed into a
/// field is never taken: the sheet's own Done, Close and fields have the keys then. The
/// arrows stay on under the player at its compact height, where the page is still read and
/// turned (addendum A5) and the player has no use for them.
struct ReaderKeyboardShortcuts: View {
    let reader: ReaderModel
    /// The book's text is shown (Esc closes a book that failed to open too).
    let isReading: Bool
    /// A sheet or an alert is up over the reader.
    let isCovered: Bool
    /// A sheet that covers the page, or an alert, is up: the player at its compact height
    /// leaves the page usable, so it alone turns off the other keys but not the arrows.
    let arrowsCovered: Bool
    let search: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            Button("Close", action: close)
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(isCovered)
            Group {
                Button(reader.isListeningAudible ? LocalizedStringKey("Pause") : LocalizedStringKey("Play")) {
                    Task { await reader.playOrPause() }
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(isCovered)
                Button("Search This Book", action: search)
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(isCovered)
                arrows
                    .disabled(arrowsCovered)
            }
            .disabled(!isReading)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var arrows: some View {
        if reader.appearance.pageTurn.scrolls {
            Button("Scroll Up") { reader.keyboardMove(forward: false) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("Scroll Down") { reader.keyboardMove(forward: true) }
                .keyboardShortcut(.downArrow, modifiers: [])
        } else {
            Button("Previous Page") { reader.keyboardMove(forward: false) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Page") { reader.keyboardMove(forward: true) }
                .keyboardShortcut(.rightArrow, modifiers: [])
        }
    }
}
