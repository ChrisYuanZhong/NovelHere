import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import ListeningShared
import SwiftUI

/// The reader's contents sheet (PLAN 10 sheets: TOC / bookmarks / search; decision 121: the
/// replacements), four segments: 目录 (the book's nested table of contents, where the reader
/// is marked), 书签 (the book's bookmarks), 搜索 (in-book search) and 替换 (the book's text
/// replacements and pronunciations, `ReplacementList`). Choosing an entry, a bookmark or a
/// hit goes there through the reader (`ReaderNavigating.jump`; a hit is marked for a moment)
/// and closes the sheet.
///
/// The search belongs to the sheet, not to its segment: switching to the contents and back
/// keeps the query and its results, and closing the sheet stops it. Searching opens the
/// sheet to its full height, where the keyboard leaves room for results. The replacements
/// belong to the sheet in the same way, and open it to its full height too: their page is a
/// list with an editor pushed over it.
struct ReaderContentsSheet: View {
    enum Segment: Hashable, CaseIterable {
        case contents, bookmarks, search, replacements

        /// The segments that open the sheet at its full height.
        var opensLarge: Bool { self == .search || self == .replacements }
    }

    let reader: any ReaderNavigating
    let book: BookRecord
    /// The chapter and top line on screen when the sheet opened, as a place of the stored
    /// text (decision 121), which the contents' entries are places of.
    let current: TextPosition
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The book's untitled chapters, for the bookmarks' and hits' chapter names ("Part N" as
    /// the contents number them); nil until the outline is read.
    @State private var untitled: UntitledParts?
    @State private var segment = Segment.contents
    @State private var detent = PresentationDetent.medium
    @State private var search = BookSearch()
    @State private var replacements = BookReplacements()
    /// What the replacements page opens over itself the first time it shows.
    @State private var replacementsOpening: ReplacementList.Opening?
    /// Each segment's width (design-2 §11). Fixed: the control's symbols are bar items'
    /// size at every text size, and a width grown with the text overflowed the bar beside
    /// Done at the accessibility sizes.
    private static let segmentWidth: CGFloat = 56

    /// - Parameters:
    ///   - segment: the segment it opens at; the search and the replacements open at full
    ///     height.
    ///   - replacementsOpening: what the replacements page opens over itself the first time
    ///     it shows (`-NHOpenContents`).
    init(
        reader: any ReaderNavigating, book: BookRecord, current: TextPosition, segment: Segment = .contents,
        replacementsOpening: ReplacementList.Opening? = nil
    ) {
        self.reader = reader
        self.book = book
        self.current = current
        _segment = State(initialValue: segment)
        _detent = State(initialValue: segment.opensLarge ? .large : .medium)
        _replacementsOpening = State(initialValue: replacementsOpening)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch segment {
                case .contents:
                    ContentsTOCList(book: book, current: current, onChoose: goToStored)
                        .background { plainListPage }
                case .bookmarks:
                    BookmarkList(reader: reader, bookID: book.id, untitled: untitled, onChoose: goToStored)
                        .background { plainListPage }
                case .search:
                    BookSearchList(search: search, bookID: book.id, untitled: untitled, onChoose: go)
                        .background { plainListPage }
                case .replacements:
                    ReplacementList(
                        replacements: replacements, reader: reader, bookID: book.id, opening: $replacementsOpening)
                }
            }
            .navigationTitle(book.metadata.title)
            .navigationBarTitleDisplayMode(.inline)
            // The title names the page for VoiceOver and the back menu; the bar does not
            // draw it (a wide bar, an iPad's or a turned iPhone's, has room for it beside
            // the control).
            .toolbar(removing: .title)
            .toolbar {
                // A leading item, not the principal one: the control is too wide to sit in
                // the middle beside Done, so the bar put it at the leading edge anyway, and
                // while a pushed page (the replacement editor, the guide) went back the bar
                // laid it out beside that page's back button, squeezed and under it, and
                // moved it into place only when the transition ended. As a leading item it
                // takes the back button's place as that goes.
                ToolbarItem(placement: .topBarLeading) {
                    // Symbols, not words (the owner's call; HIG allows either, never a mix).
                    // VoiceOver reads each segment's name. Sized to its symbols the control
                    // gave each segment about 38 points (measured, iOS 27), under the 44-point
                    // target, so it gets a width that leaves each segment 56 (design-2 §11).
                    Picker("Show", selection: $segment) {
                        Label("Contents", systemImage: "list.bullet").labelStyle(.iconOnly).tag(Segment.contents)
                        Label("Bookmarks", systemImage: "bookmark").labelStyle(.iconOnly).tag(Segment.bookmarks)
                        Label("Search", systemImage: "magnifyingglass").labelStyle(.iconOnly).tag(Segment.search)
                        Label("Replacements", systemImage: "arrow.left.arrow.right").labelStyle(.iconOnly)
                            .tag(Segment.replacements)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: CGFloat(Segment.allCases.count) * Self.segmentWidth)
                }
                // The control is its own capsule: the bar's would be a second ring around it.
                .sharedBackgroundHidden()
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        // Esc on a hardware keyboard closes the sheet.
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        // Over whichever page shows: a change of the replacements that could not be saved.
        .saveFailureAlert($replacements.failure)
        .sheetDetents([.medium, .large], selection: $detent)
        .readerSheetColorScheme()
        .onChange(of: segment) { _, segment in
            if segment.opensLarge { detent = .large }
            if segment == .search { search.searchAgainIfStale(bookID: book.id, services: model.services) }
        }
        // The hits are offsets of the shown text: once the reader shows another (a text
        // replacement changed, decision 121) they are stale, and are found again while the
        // search is what the sheet shows, else when it next is.
        .onChange(of: reader.textVersion, initial: true) { _, version in
            search.readerTextChanged(to: version)
            if segment == .search { search.searchAgainIfStale(bookID: book.id, services: model.services) }
        }
        .task { untitled = try? await model.services.library.outline(bookID: book.id).untitledParts }
        .onDisappear { search.stop() }
    }

    /// Behind a plain list while the sheet is at its full height: the color the list's rows
    /// have there. On iOS 26 and later the system draws the rows opaque at that height but not
    /// the list, so the sheet's own tint showed as gray bands at every section heading. At the
    /// medium height both are clear, over the glass.
    @ViewBuilder
    private var plainListPage: some View {
        if detent == .large {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
        }
    }

    /// Goes to a search hit, a place of the shown text, with `mark` marked, and closes the
    /// sheet.
    private func go(to position: TextPosition, mark: Range<Int>?) {
        reader.jump(to: position, mark: mark)
        dismiss()
    }

    /// Goes to a contents entry or a bookmark, places of the stored text (decision 121),
    /// and closes the sheet.
    private func goToStored(_ position: TextPosition, mark: Range<Int>?) {
        reader.jump(toStored: position)
        dismiss()
    }
}
