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
///
/// The entries' places, the reader's place they are compared with (`current`) and the place
/// handed to `onChoose` are all places of the stored text (decision 121): a text replacement
/// moves none of them.
struct ContentsTOCList: View {
    let book: BookRecord
    let current: TextPosition
    let onChoose: (TextPosition, Range<Int>?) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detected: [TOCEntry]?
    @State private var chapterList: [TOCEntry] = []
    /// The contents as worked out from the entries, once for as long as they stay the same.
    @State private var trees = ContentsTreeCache()
    /// The open parents once one was opened or closed by hand; nil until then: those where
    /// the reader is (`ContentsTree.initialExpansion`), each time the sheet opens, not kept
    /// across openings (the owner: collapsed by default).
    @State private var chosenExpansion: Set<Int>?
    @ScaledMetric(relativeTo: .body) private var indentStep = 16.0
    @AccessibilityFocusState private var focus: RowFocus?

    /// One of a row's two buttons, for VoiceOver's focus. A volume's row in the list and the
    /// header it becomes are two places: focus goes from one to the other.
    private struct RowFocus: Hashable {
        var entry: Int
        var isChevron: Bool
        var isHeader: Bool
    }

    var body: some View {
        let tree = trees.tree(entries: entries, current: current)
        let expanded = chosenExpansion ?? tree.initialExpansion
        let marked = tree.outline.shownCurrent(tree.currentIndex, expanded: expanded)
        ScrollViewReader { proxy in
            // An open top-level parent heads its section (requests-5 decision 37): its row
            // stays pinned at the top as its chapters scroll under it, with its chevron to
            // close it; every other row is a plain row, as before.
            // Each row is one view whatever it holds, with no condition around it: then the
            // list makes only the rows on screen, not a long book's thousands. The rows and
            // the entries they name come from the same tree, so every index is one it has.
            List {
                ForEach(tree.outline.sections(expanded: expanded)) { section in
                    Section {
                        ForEach(section.rows, id: \.entry) { row in
                            rowView(row, in: tree, isMarked: row.entry == marked, proxy: proxy)
                        }
                    } header: {
                        if let header = section.header {
                            rowView(header, in: tree, isMarked: header.entry == marked, isHeader: true, proxy: proxy)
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
            .onChange(of: tree.entries) {
                chosenExpansion = nil
                let shown = tree.outline.shownCurrent(tree.currentIndex, expanded: tree.initialExpansion)
                if let shown { proxy.scrollTo(shown, anchor: .center) }
            }
        }
        .task(id: book.id) {
            if book.format == .pdf, UserDefaults.standard.bool(forKey: PDFContentsPreference.key(book.id)),
               await model.services.library.hasPDFBookmarks(book) {
                detected = try? await model.services.library.automaticContents(for: book)
            }
            guard book.toc.isEmpty, let outline = try? await model.services.library.outline(bookID: book.id) else { return }
            chapterList = outline.chapters.map { TOCEntry(title: $0.title, chapterIndex: $0.index) }
        }
    }

    // MARK: - Rows

    /// The title button (go there, or for a parent that is only a label, show or hide its
    /// entries) and, for a parent with a page of its own, the chevron button beside it.
    private func rowView(
        _ row: TOCOutline.Row, in tree: ContentsTree, isMarked: Bool, isHeader: Bool = false, proxy: ScrollViewProxy
    ) -> some View {
        let entry = tree.entries[row.entry]
        let isCurrent = row.entry == tree.currentIndex
        let hasTarget = tree.outline.hasOwnTarget(row.entry, entries: tree.entries)
        let togglesOnTap = row.isParent && !hasTarget
        return HStack(spacing: 0) {
            Button {
                if togglesOnTap { toggle(row.entry, in: tree, proxy: proxy) } else { onChoose(entry.position, nil) }
            } label: {
                HStack(spacing: 8) {
                    title(entry, partNumber: tree.partNumbers[row.entry])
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
                // The whole height takes the tap, not only the title's line.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            // Its own style per button: two default buttons in a list row would both fire.
            .buttonStyle(.plain)
            .accessibilityFocused($focus, equals: RowFocus(entry: row.entry, isChevron: false, isHeader: isHeader))
            .accessibilityAddTraits(isMarked ? .isSelected : [])
            .accessibilityValue(
                Self.value(
                    togglesOnTap: togglesOnTap, isExpanded: row.isExpanded, containsCurrent: isMarked && !isCurrent))
            .accessibilityActions {
                if row.isParent {
                    Button(row.isExpanded ? "Collapse" : "Expand") { toggle(row.entry, in: tree, proxy: proxy) }
                }
            }
            if row.isParent && hasTarget {
                Button { toggle(row.entry, byChevron: true, in: tree, proxy: proxy) } label: {
                    chevron(isExpanded: row.isExpanded)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityFocused($focus, equals: RowFocus(entry: row.entry, isChevron: true, isHeader: isHeader))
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
            Text(verbatim: ChapterLabel.part(partNumber))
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
    ///
    /// A top-level row becomes its section's header, or a plain row again: VoiceOver's focus
    /// goes to the same button of the new one, or it would be lost among thousands.
    private func toggle(_ entry: Int, byChevron: Bool = false, in tree: ContentsTree, proxy: ScrollViewProxy) {
        var expanded = chosenExpansion ?? tree.initialExpansion
        let wasOpen = expanded.remove(entry) != nil
        if !wasOpen { expanded.insert(entry) }
        let isVolume = tree.outline.ancestors(of: entry).isEmpty
        let closesVolume = wasOpen && isVolume
        if closesVolume {
            chosenExpansion = expanded
        } else {
            withAnimation(reduceMotion ? nil : .snappy) { chosenExpansion = expanded }
        }
        guard isVolume else { return }
        // Once the list has the row again.
        Task {
            if closesVolume { proxy.scrollTo(entry) }
            // The row scrolled to is made with the next frame.
            await DisplayFrame.next()
            focus = RowFocus(entry: entry, isChevron: byChevron, isHeader: !wasOpen)
        }
    }

    // MARK: - Entries

    private var entries: [TOCEntry] {
        detected ?? (book.toc.isEmpty ? chapterList : book.toc)
    }
}

/// What the contents list shows, worked out from its entries: a web novel has thousands, so
/// this is done once, not at every draw. The outline's indices are always `entries`' own.
final class ContentsTree {
    let entries: [TOCEntry]
    let current: TextPosition
    let outline: TOCOutline
    /// The last entry at or before the reader's place.
    let currentIndex: Int?
    /// Each entry's "Part N" number; nil for a titled one.
    let partNumbers: [Int?]
    /// The parents open when the sheet opens: the path to the current entry.
    let initialExpansion: Set<Int>

    init(entries: [TOCEntry], current: TextPosition) {
        self.entries = entries
        self.current = current
        outline = TOCOutline(entries)
        currentIndex = entries.lastIndex { $0.position <= current }
        partNumbers = UntitledParts.numbers(of: entries)
        initialExpansion = outline.initialExpansion(current: currentIndex)
    }
}

/// Keeps the list's tree while its entries and the reader's place stay the same. Made empty,
/// so making the view again costs nothing, and filled as the list is first drawn, so the
/// list has its rows when it first appears and can scroll to the current one. Not observed.
final class ContentsTreeCache {
    private var kept: ContentsTree?

    func tree(entries: [TOCEntry], current: TextPosition) -> ContentsTree {
        // The same array compares at once, without its entries being read.
        if let kept, kept.current == current, kept.entries == entries { return kept }
        let tree = ContentsTree(entries: entries, current: current)
        kept = tree
        return tree
    }
}
