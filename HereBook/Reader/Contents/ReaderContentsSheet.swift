import CoreModel
import ListeningContracts
import SwiftUI

/// The reader's contents sheet (PLAN 10 sheets: TOC / bookmarks / search), three segments:
/// 目录 (the book's nested table of contents, where the reader is marked), 书签 (the
/// book's bookmarks) and 搜索 (in-book search). Choosing an entry, a bookmark or a hit goes
/// there through the reader (`ReaderNavigating.jump`; a hit is marked for a moment) and
/// closes the sheet.
///
/// The search belongs to the sheet, not to its segment: switching to the contents and back
/// keeps the query and its results, and closing the sheet stops it. Searching opens the
/// sheet to its full height, where the keyboard leaves room for results.
struct ReaderContentsSheet: View {
    enum Segment: Hashable, CaseIterable {
        case contents, bookmarks, search
    }

    let reader: any ReaderNavigating
    let book: BookRecord
    /// The chapter and top line on screen when the sheet opened.
    let current: TextPosition
    @Environment(\.dismiss) private var dismiss
    @State private var segment = Segment.contents
    @State private var detent = PresentationDetent.medium
    @State private var search = BookSearch()
    /// Each segment's width: 56 at the default text size (design-2 §11), grown with the
    /// text size so the symbols aren't clipped.
    @ScaledMetric(relativeTo: .body) private var segmentWidth: CGFloat = 56

    var body: some View {
        NavigationStack {
            Group {
                switch segment {
                case .contents:
                    ContentsTOCList(book: book, current: current, onChoose: go)
                case .bookmarks:
                    BookmarkList(reader: reader, bookID: book.id, onChoose: go)
                case .search:
                    BookSearchList(search: search, bookID: book.id, onChoose: go)
                }
            }
            .navigationTitle(book.metadata.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    // Symbols, not words (the owner's call; HIG allows either, never a mix).
                    // VoiceOver reads each segment's name. Sized to its symbols the control
                    // gave each segment about 38 points (measured, iOS 27), under the 44-point
                    // target, so it gets a width that leaves each segment 56 (design-2 §11),
                    // more at larger text sizes (`segmentWidth`).
                    Picker("Show", selection: $segment) {
                        Label("Contents", systemImage: "list.bullet").labelStyle(.iconOnly).tag(Segment.contents)
                        Label("Bookmarks", systemImage: "bookmark").labelStyle(.iconOnly).tag(Segment.bookmarks)
                        Label("Search", systemImage: "magnifyingglass").labelStyle(.iconOnly).tag(Segment.search)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: CGFloat(Segment.allCases.count) * segmentWidth)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .readerSheetColorScheme()
        .onChange(of: segment) { _, segment in
            if segment == .search { detent = .large }
        }
        .onDisappear { search.stop() }
    }

    /// Goes to a place in the book with `mark` (a search hit) marked, and closes the sheet.
    private func go(to position: TextPosition, mark: Range<Int>?) {
        reader.jump(to: position, mark: mark)
        dismiss()
    }
}
