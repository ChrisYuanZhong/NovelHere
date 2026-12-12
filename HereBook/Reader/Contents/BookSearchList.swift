import BookLibrary
import CoreModel
import SwiftUI

/// The search segment: the system's search field (focused when the segment opens empty; on
/// iOS 27 it sits at the bottom while active, above the keyboard), the number of hits so
/// far, and the hits under their chapters' titles as they come, each with its match
/// emphasized in its snippet. When the library stopped at its limit, the list says so.
/// Choosing a hit goes to it with the match marked: a hit's place and range are offsets of
/// the shown text (decision 121), which is what `onChoose` takes here.
struct BookSearchList: View {
    @Bindable var search: BookSearch
    let bookID: String
    /// The book's untitled chapters, for "Part N".
    let untitled: UntitledParts?
    let onChoose: (TextPosition, Range<Int>?) -> Void
    @Environment(AppModel.self) private var model
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        List {
            if search.hitCount > 0 {
                Section {
                    summary
                }
            }
            ForEach(search.chapters) { chapter in
                Section {
                    ForEach(chapter.hits, id: \.utf16Range.lowerBound) { hit in
                        Button {
                            onChoose(hit.position, hit.utf16Range)
                        } label: {
                            SearchHitRow(hit: hit)
                        }
                        .tint(.primary)
                    }
                } header: {
                    Text(verbatim: ChapterLabel.name(chapter.title, index: chapter.chapterIndex, parts: untitled))
                }
            }
        }
        .listStyle(.plain)
        .overlay { emptyState }
        .searchable(
            text: $search.query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search This Book")
        )
        // The segments and Done stay while the field is active.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .searchFocused($isFieldFocused)
        // A word in a book, not a sentence: Latin letters match whatever their case anyway.
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        // Not on the letters an input method holds marked, only once they are committed.
        .onCommittedTextChange(of: search.query) { query in
            search.queryChanged(query, bookID: bookID, services: model.services, now: false)
        }
        .onSubmit(of: .search) {
            search.queryChanged(search.query, bookID: bookID, services: model.services, now: true)
        }
        .onAppear {
            if search.query.isEmpty { isFieldFocused = true }
        }
    }

    /// How many hits, while they come and after; the limit's notice when the library
    /// stopped there, or why the search stopped after some hits.
    @ViewBuilder
    private var summary: some View {
        HStack(spacing: 8) {
            Text("^[\(search.hitCount) result](inflect: true)")
                .monospacedDigit()
            if search.status == .searching {
                ProgressView()
                    .accessibilityLabel("Searching…")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        if case .capped(let limit) = search.status {
            Text("Only the first \(limit) results are shown. Type more to narrow the search.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        // A search that stopped partway says why under the hits it found.
        if case .failed(let message) = search.status {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch search.status {
        case .idle:
            ContentUnavailableView(
                "Search This Book", systemImage: "magnifyingglass", description: Text("Find words anywhere in the book."))
        case .searching where search.hitCount == 0:
            ProgressView("Searching…")
        case .finished where search.hitCount == 0:
            ContentUnavailableView.search(text: search.searchedQuery)
        case .failed(let message) where search.hitCount == 0:
            ContentUnavailableView("Couldn't Search the Book", systemImage: "exclamationmark.triangle", description: Text(message))
        default:
            EmptyView()
        }
    }
}
