import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import ListeningShared
import SwiftUI

/// The contents segment: the book's table of contents, nested by indentation as the TOC
/// nests, scrolled to and marked at the last entry at or before where the reader is. A book
/// without a TOC lists its chapters by title, read from the library's outline.
struct ContentsTOCList: View {
    let book: BookRecord
    let current: TextPosition
    let onChoose: (TextPosition, Range<Int>?) -> Void
    @Environment(AppModel.self) private var model
    @State private var chapterList: [TOCEntry] = []
    @ScaledMetric(relativeTo: .body) private var indentStep = 16.0

    var body: some View {
        ScrollViewReader { proxy in
            List(entries.indices, id: \.self) { index in
                let entry = entries[index]
                let isCurrent = index == currentIndex
                Button {
                    onChoose(entry.position, nil)
                } label: {
                    HStack {
                        Text(entry.title)
                            .fontWeight(isCurrent ? .semibold : .regular)
                            .padding(.leading, CGFloat(min(entry.level, 4)) * indentStep)
                        Spacer(minLength: 8)
                        if isCurrent {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.primary)
                                .accessibilityLabel("Current")
                        }
                    }
                }
                // An entry reads as text, not as a tinted button.
                .tint(.primary)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
            .listStyle(.plain)
            .onAppear {
                if let currentIndex { proxy.scrollTo(currentIndex, anchor: .center) }
            }
            .onChange(of: entries.count) {
                if let currentIndex { proxy.scrollTo(currentIndex, anchor: .center) }
            }
        }
        .task {
            guard book.toc.isEmpty, let outline = try? await model.services.library.outline(bookID: book.id) else { return }
            chapterList = outline.chapters.map { TOCEntry(title: $0.title, chapterIndex: $0.index) }
        }
    }

    private var entries: [TOCEntry] {
        book.toc.isEmpty ? chapterList : book.toc
    }

    /// The last entry at or before the reader's place.
    private var currentIndex: Int? {
        entries.lastIndex { $0.position <= current }
    }
}
