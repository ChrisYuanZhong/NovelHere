import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import ListeningShared
import SwiftUI

/// The reader's table of contents (PLAN 10 sheets: TOC), nested by indentation as the
/// book's TOC nests, scrolled to where the reader is. A book without a TOC lists its
/// chapters. Choosing an entry goes there and closes the sheet.
struct ReaderContentsView: View {
    let book: BookRecord
    /// The chapter and top line on screen.
    let current: TextPosition
    let choose: (TextPosition) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chapterList: [TOCEntry] = []

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    Button {
                        choose(entry.position)
                        dismiss()
                    } label: {
                        HStack {
                            Text(entry.title)
                                .foregroundStyle(.primary)
                                .padding(.leading, CGFloat(min(entry.level, 4)) * 16)
                            Spacer(minLength: 8)
                            if index == currentIndex {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("Current")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .onAppear {
                    if let currentIndex { proxy.scrollTo(currentIndex, anchor: .center) }
                }
                .onChange(of: entries.count) {
                    if let currentIndex { proxy.scrollTo(currentIndex, anchor: .center) }
                }
            }
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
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
