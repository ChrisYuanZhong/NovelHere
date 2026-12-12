import CoreModel
import Listening
import SwiftUI
import TTSPlanning

/// The replacements segment of the reader's contents sheet (decision 121): this book's text
/// replacements (shown in the reading text of the whole book and read aloud) and its
/// pronunciations (read aloud only), each section in the order its rules are applied.
///
/// - A tap on a rule opens its editor; its switch turns it on or off.
/// - Edit shows the handles: a rule is dragged within its own section. A swipe removes it,
///   after a confirmation.
/// - Each section ends with its Add row.
/// - A rule the library left out of the book because it took too long says so in its row.
/// - The question mark opens the guide; its Try This opens the editor with the example.
///
/// Every change is applied at once (`BookReplacements`): the book under the sheet lays out
/// again by itself, and nothing asks about the stored audio, which is kept.
struct ReplacementList: View {
    /// What the page opens on top of itself, once the rules are listed.
    enum Opening: String {
        /// The editor for a new text replacement.
        case newText = "new-text"
        /// The editor for a new pronunciation.
        case newPronunciation = "new-pronunciation"
        /// The editor of the first rule listed, when there is one.
        case first
        /// The guide.
        case guide
    }

    @Bindable var replacements: BookReplacements
    let reader: any ReaderNavigating
    let bookID: String
    /// Taken once: nil after the page has opened it.
    @Binding var opening: Opening?

    @Environment(AppModel.self) private var model
    @State private var editMode = EditMode.inactive
    @State private var editing: ReplacementEditorView.Target?
    @State private var isShowingGuide = false
    /// The example the guide's Try This opened the editor with.
    @State private var tried: ReplacementEditorView.Target?
    @State private var removal: ReplacementRule?

    var body: some View {
        Group {
            if replacements.isLoaded {
                List {
                    section(.text)
                    section(.pronunciation)
                }
            } else {
                ProgressView()
            }
        }
        .toolbar {
            // At the bottom: the bar at the top holds the four segments and Done, and has no
            // room beside them on an iPhone.
            ToolbarItemGroup(placement: .bottomBar) {
                if !replacements.rules.isEmpty {
                    EditButton()
                }
                Spacer()
                Button("Replacement Guide", systemImage: "questionmark.circle") { isShowingGuide = true }
                    .accessibilityIdentifier("replacements.guide")
            }
        }
        .environment(\.editMode, $editMode)
        .navigationDestination(item: $editing) { target in
            editor(target)
        }
        .navigationDestination(isPresented: $isShowingGuide) {
            ReplacementGuideView { example in
                tried = .new(example.draft(appLanguage: ReplacementGuide.appLanguage))
            }
            .navigationDestination(item: $tried) { target in
                // Saved: back to the list, where the new rule is, past the guide.
                editor(target) {
                    tried = nil
                    isShowingGuide = false
                }
            }
        }
        // The example goes with the guide, whichever way the guide leaves: one kept would
        // open its editor again with the next guide, and saving there would write over the
        // rule saved from it before (the same id) instead of adding one (decision 121).
        .onChange(of: isShowingGuide) { _, isShowing in
            tried = Self.tried(tried, guideShows: isShowing)
        }
        .task { await replacements.follow(bookID: bookID, services: model.services) }
        .task { await replacements.followStalls(bookID: bookID, services: model.services) }
        .onChange(of: replacements.rules.isEmpty) { _, isEmpty in
            if isEmpty { editMode = .inactive }
        }
        .onChange(of: replacements.isLoaded, initial: true) { _, isLoaded in
            if isLoaded { open() }
        }
    }

    private func section(_ kind: ReplacementDraft.Kind) -> some View {
        let rules = replacements.rules(kind)
        return Section {
            ForEach(rules) { rule in
                row(rule)
            }
            .onMove { source, destination in
                replacements.move(kind, from: source, to: destination)
            }
            Button {
                editing = .new(ReplacementDraft(new: kind))
            } label: {
                switch kind {
                case .text: Label("Add Text Replacement", systemImage: "plus")
                case .pronunciation: Label("Add Pronunciation", systemImage: "plus")
                }
            }
            .accessibilityIdentifier(kind == .text ? "replacements.addText" : "replacements.addPronunciation")
        } header: {
            switch kind {
            case .text: Text("Text Replacements")
            case .pronunciation: Text("Pronunciations")
            }
        } footer: {
            switch kind {
            case .text:
                Text("Changes the text of the whole book, on the page and read aloud. The book's file stays as it is.")
            case .pronunciation:
                Text("Changes only how the text is read aloud.")
            }
        }
    }

    private func row(_ rule: ReplacementRule) -> some View {
        ReplacementRow(
            rule: rule, isStalled: replacements.stalled.contains(rule.id),
            isEnabled: Binding(get: { rule.isEnabled }, set: { replacements.setEnabled($0, rule) }),
            onEdit: { editing = .edit(rule) },
            onMoveUp: replacements.canMove(rule, up: true) ? { replacements.move(rule, up: true) } : nil,
            onMoveDown: replacements.canMove(rule, up: false) ? { replacements.move(rule, up: false) } : nil,
            onRemove: { removal = rule }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Remove", systemImage: "trash") { removal = rule }
                .tint(.red)
        }
        // Anchored to the row (a popover from it on an iPad).
        .confirmationDialog(
            Text("Remove “\(ReplacementText.named(rule.pattern))”?"), isPresented: isConfirmingRemoval(of: rule.id),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) { replacements.remove(rule) }
        }
    }

    private func editor(_ target: ReplacementEditorView.Target, onSaved: (() -> Void)? = nil) -> some View {
        ReplacementEditorView(
            target: target, bookID: bookID, chapterIndex: reader.currentStoredPosition.chapterIndex,
            replacements: replacements, onSaved: onSaved)
    }

    /// The example the guide's Try This opened, as it stands once the guide shows or has
    /// left: none without the guide.
    static func tried(_ tried: ReplacementEditorView.Target?, guideShows: Bool) -> ReplacementEditorView.Target? {
        guideShows ? tried : nil
    }

    private func isConfirmingRemoval(of id: UUID) -> Binding<Bool> {
        Binding(get: { removal?.id == id }, set: { if !$0, removal?.id == id { removal = nil } })
    }

    /// `opening`, once.
    private func open() {
        guard let opening else { return }
        self.opening = nil
        switch opening {
        case .newText: editing = .new(ReplacementDraft(new: .text))
        case .newPronunciation: editing = .new(ReplacementDraft(new: .pronunciation))
        case .first: editing = replacements.rules.first.map { .edit($0) }
        case .guide: isShowingGuide = true
        }
    }
}
