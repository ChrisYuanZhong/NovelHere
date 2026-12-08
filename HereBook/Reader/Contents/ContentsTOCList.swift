import BookLibrary
import CoreModel
import Listening
import ListeningContracts
import ListeningShared
import SwiftUI

/// The contents segment (design-2 §6.2): the book's table of contents as a tree
/// (`TOCOutline`), the upper levels collapsed when the sheet opens except the path to where
/// the reader is, which is open, with that entry marked and scrolled to. A volume (卷) with a
/// title page of its own opens it when tapped, and its trailing chevron shows or hides its
/// chapters (as the Mail app's mailboxes); a parent that is only a label shows or hides its
/// entries when tapped. An open volume's row is its section's header (requests-5 decision
/// 37, `TOCOutline.sections`): it stays pinned at the top while its chapters scroll under
/// it, so its chevron closes it from anywhere in them and the other volumes are then a tap
/// away. A flat contents, and a book without one (its chapters listed by title, read from
/// the library's outline), are the plain list they always were.
struct ContentsTOCList: View {
    let book: BookRecord
    let current: TextPosition
    let onChoose: (TextPosition, Range<Int>?) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chapterList: [TOCEntry] = []
    @State private var outline: TOCOutline
    /// The open parents: set from where the reader is each time the sheet opens, not kept
    /// across openings (the owner: collapsed by default).
    @State private var expanded: Set<Int>
    @ScaledMetric(relativeTo: .body) private var indentStep = 16.0

    init(book: BookRecord, current: TextPosition, onChoose: @escaping (TextPosition, Range<Int>?) -> Void) {
        self.book = book
        self.current = current
        self.onChoose = onChoose
        let outline = TOCOutline(book.toc)
        _outline = State(initialValue: outline)
        _expanded = State(initialValue: outline.initialExpansion(current: Self.currentIndex(in: book.toc, at: current)))
    }

    var body: some View {
        let entries = entries
        let currentIndex = Self.currentIndex(in: entries, at: current)
        let marked = outline.shownCurrent(currentIndex, expanded: expanded)
        let partNumbers = Self.partNumbers(of: entries)
        ScrollViewReader { proxy in
            // An open top-level parent heads its section (requests-5 decision 37): its row
            // stays pinned at the top as its chapters scroll under it, with its chevron to
            // close it; every other row is a plain row, as before.
            List {
                ForEach(outline.sections(expanded: expanded)) { section in
                    Section {
                        ForEach(section.rows, id: \.entry) { row in
                            if entries.indices.contains(row.entry) {
                                rowView(row, entry: entries[row.entry], entries: entries, partNumber: partNumbers[row.entry],
                                        isMarked: row.entry == marked, isCurrent: row.entry == currentIndex, proxy: proxy)
                            }
                        }
                    } header: {
                        if let header = section.header, entries.indices.contains(header.entry) {
                            rowView(header, entry: entries[header.entry], entries: entries,
                                    partNumber: partNumbers[header.entry], isMarked: header.entry == marked,
                                    isCurrent: header.entry == currentIndex, proxy: proxy)
                                .id(header.entry)
                                .textCase(nil)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(0)
            .environment(\.defaultMinListHeaderHeight, 0)
            .onAppear {
                if let marked { proxy.scrollTo(marked, anchor: .center) }
            }
            .onChange(of: entries.count) {
                outline = TOCOutline(entries)
                expanded = outline.initialExpansion(current: currentIndex)
                let shown = outline.shownCurrent(currentIndex, expanded: expanded)
                if let shown { proxy.scrollTo(shown, anchor: .center) }
            }
        }
        .task {
            guard book.toc.isEmpty, let outline = try? await model.services.library.outline(bookID: book.id) else { return }
            chapterList = outline.chapters.map { TOCEntry(title: $0.title, chapterIndex: $0.index) }
        }
    }

    // MARK: - Rows

    /// The title button (go there, or for a parent that is only a label, show or hide its
    /// entries) and, for a parent with a page of its own, the chevron button beside it.
    @ViewBuilder
    private func rowView(
        _ row: TOCOutline.Row, entry: TOCEntry, entries: [TOCEntry], partNumber: Int?, isMarked: Bool, isCurrent: Bool,
        proxy: ScrollViewProxy
    ) -> some View {
        let hasTarget = outline.hasOwnTarget(row.entry, entries: entries)
        let togglesOnTap = row.isParent && !hasTarget
        HStack(spacing: 0) {
            Button {
                if togglesOnTap { toggle(row.entry, proxy: proxy) } else { onChoose(entry.position, nil) }
            } label: {
                HStack(spacing: 8) {
                    title(entry, partNumber: partNumber)
                        .fontWeight(isMarked ? .semibold : .regular)
                        .padding(.leading, CGFloat(min(row.depth, 4)) * indentStep)
                    Spacer(minLength: 0)
                    if isMarked {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.primary)
                            .accessibilityLabel("Current")
                            .accessibilityHidden(!isCurrent)
                    }
                    if togglesOnTap { chevron(isExpanded: row.isExpanded) }
                }
                .contentShape(Rectangle())
                .frame(minHeight: 44)
            }
            // Its own style per button: two default buttons in a list row would both fire.
            .buttonStyle(.plain)
            .accessibilityAddTraits(isMarked ? .isSelected : [])
            .accessibilityValue(
                Self.value(
                    togglesOnTap: togglesOnTap, isExpanded: row.isExpanded, containsCurrent: isMarked && !isCurrent))
            .accessibilityActions {
                if row.isParent {
                    Button(row.isExpanded ? "Collapse" : "Expand") { toggle(row.entry, proxy: proxy) }
                }
            }
            if row.isParent && hasTarget {
                Button { toggle(row.entry, proxy: proxy) } label: {
                    chevron(isExpanded: row.isExpanded)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Named for its volume: VoiceOver's rotor and Voice Control list many of them.
                .accessibilityLabel(
                    row.isExpanded
                        ? Text("Collapse \(entry.title)", comment: "Contents: VoiceOver name of the chevron that hides a volume's chapters; the volume's title (收起第一卷).")
                        : Text("Expand \(entry.title)", comment: "Contents: VoiceOver name of the chevron that shows a volume's chapters; the volume's title (展开第一卷)."))
            }
        }
    }

    /// The title button's VoiceOver value: for a parent that is only a label (its tap shows
    /// or hides its entries, its chevron hidden from VoiceOver), whether it is open; and
    /// whether it holds the chapter the reader is in.
    private static func value(togglesOnTap: Bool, isExpanded: Bool, containsCurrent: Bool) -> Text {
        switch (togglesOnTap, isExpanded, containsCurrent) {
        case (false, _, true):
            Text("Contains the current chapter")
        case (false, _, false):
            Text(verbatim: "")
        case (true, true, false):
            Text("Expanded", comment: "Contents: VoiceOver value of a volume row whose chapters show (已展开).")
        case (true, true, true):
            Text(
                "Expanded, contains the current chapter",
                comment: "Contents: VoiceOver value of a volume row whose chapters show and hold the reader's chapter (已展开，包含当前章节).")
        case (true, false, false):
            Text("Collapsed", comment: "Contents: VoiceOver value of a volume row whose chapters are hidden (已收起).")
        case (true, false, true):
            Text(
                "Collapsed, contains the current chapter",
                comment: "Contents: VoiceOver value of a volume row whose chapters are hidden and hold the reader's chapter (已收起，包含当前章节).")
        }
    }

    /// The entry's title, or for an untitled one (a TXT book's text before its first heading,
    /// or a file without headings, cut into parts) "Part 3" by its place among them.
    private func title(_ entry: TOCEntry, partNumber: Int?) -> Text {
        if let partNumber {
            Text("Part \(partNumber)", comment: "Contents: an untitled part of a TXT book (text without a heading, cut into parts), numbered from 1 among the untitled parts.")
        } else {
            Text(verbatim: entry.title)
        }
    }

    private func chevron(isExpanded: Bool) -> some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .accessibilityHidden(true)
    }

    /// Opens or closes a parent. A top-level one closed from its pinned row, its chapters
    /// scrolled far below, brings its row back into view, among the other volumes
    /// (requests-5 decision 37); one closed where it is shown stays where it is. That close
    /// is not animated: animated, the pinned header's removal left the system's scroll edge
    /// blur stuck over half the list (seen on iOS 27.1).
    private func toggle(_ entry: Int, proxy: ScrollViewProxy) {
        let closesVolume = expanded.contains(entry) && outline.ancestors(of: entry).isEmpty
        guard closesVolume else {
            withAnimation(reduceMotion ? nil : .snappy) {
                if expanded.contains(entry) { expanded.remove(entry) } else { expanded.insert(entry) }
            }
            return
        }
        expanded.remove(entry)
        // Once the list has the row again.
        Task { proxy.scrollTo(entry) }
    }

    // MARK: - Entries

    private var entries: [TOCEntry] {
        book.toc.isEmpty ? chapterList : book.toc
    }

    /// For each entry, its number among the untitled ones (1, 2, …), or nil when it has a title.
    static func partNumbers(of entries: [TOCEntry]) -> [Int?] {
        var count = 0
        return entries.map { entry in
            guard entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            count += 1
            return count
        }
    }

    /// The last entry at or before the reader's place.
    private static func currentIndex(in entries: [TOCEntry], at current: TextPosition) -> Int? {
        entries.lastIndex { $0.position <= current }
    }
}
