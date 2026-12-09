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
/// field is never taken: the sheet's own Done, Close and fields have the keys then.
struct ReaderKeyboardShortcuts: View {
    let reader: ReaderModel
    /// The book's text is shown (Esc closes a book that failed to open too).
    let isReading: Bool
    /// A sheet or an alert is up over the reader.
    let isCovered: Bool
    let search: () -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            Button("Close", action: close)
                .keyboardShortcut(.escape, modifiers: [])
            Group {
                Button(reader.isListeningAudible ? LocalizedStringKey("Pause") : LocalizedStringKey("Play")) {
                    Task { await reader.playOrPause() }
                }
                .keyboardShortcut(.space, modifiers: [])
                Button("Search This Book", action: search)
                    .keyboardShortcut("f", modifiers: .command)
                arrows
            }
            .disabled(!isReading)
        }
        .disabled(isCovered)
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
