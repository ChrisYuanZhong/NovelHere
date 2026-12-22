import Listening
import SwiftUI
import TTSPlanning

/// The replacement editor (decision 121), pushed from the Replacements page for a new rule
/// or a saved one, or from the guide with an example filled in: its kind, what to find (as
/// typed, never trimmed; plain text or a regular expression), what to put there (nothing
/// deletes), and whether the rule is used.
///
/// Under Find it says what keeps the rule from being saved, or how many times Find matches
/// in the chapter on screen (`NovelHereServices.matchCount`, asked 300 ms after the last
/// change and counted off the main actor; a count is given up when the fields change again).
/// The count has no time limit (decision 121): the line says that it is still counting until
/// the answer comes, and the rule can be saved meanwhile. A slow expression is the user's to
/// keep; the book then waits for it, and the reader says so.
///
/// Nothing here compiles or runs an expression while the page is drawn: what an expression's
/// letters say of it (`ReplacementDraft.check`) is worked out once for each Find, off the
/// main actor, and kept (`checked`). Until that has come the checkmark is off.
///
/// Every field is a change until the checkmark, which saves the rule in one commit; the book
/// under the sheet then shows and reads the new text by itself. With changes, Back asks
/// before it drops them.
struct ReplacementEditorView: View {
    /// What the editor opens with.
    struct Target: Identifiable, Hashable {
        /// The rule's id: the saved rule's, or a new rule's.
        let id: UUID
        /// Nil for a new rule.
        let saved: ReplacementRule?
        let draft: ReplacementDraft

        static func new(_ draft: ReplacementDraft) -> Target {
            Target(id: UUID(), saved: nil, draft: draft)
        }

        static func edit(_ rule: ReplacementRule) -> Target {
            Target(id: rule.id, saved: rule, draft: ReplacementDraft(rule))
        }
    }

    /// What the count is of: the count belongs to the Find it was made for.
    struct Query: Hashable {
        var find: String
        var isRegex: Bool
        var kind: ReplacementDraft.Kind
    }

    /// A finished count.
    struct Counted: Equatable {
        var query: Query
        var count: Int
    }

    /// What an expression's letters said of it, and of which Find.
    struct Checked: Equatable {
        var query: Query
        var check: ReplacementDraft.FindCheck
    }

    static let countDelay = Duration.milliseconds(300)

    let target: Target
    let bookID: String
    /// The chapter on screen, whose matches are counted.
    let chapterIndex: Int
    let replacements: BookReplacements
    /// Called after a save in place of going back one page (the guide's Try This goes back
    /// to the list).
    var onSaved: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReplacementDraft
    @State private var counted: Counted?
    @State private var checked: Checked?
    @State private var hasEditedFind = false
    @State private var isSaving = false
    @State private var isConfirmingDiscard = false
    @State private var isShowingGuide = false

    init(
        target: Target, bookID: String, chapterIndex: Int, replacements: BookReplacements, onSaved: (() -> Void)? = nil
    ) {
        self.target = target
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.replacements = replacements
        self.onSaved = onSaved
        _draft = State(initialValue: target.draft)
    }

    private var query: Query { Query(find: draft.find, isRegex: draft.isRegex, kind: draft.kind) }
    private var hasChanges: Bool { draft != target.draft }
    /// The count of the Find as it is now; nil while it is counted or when there is none.
    private var current: Counted? { counted?.query == query ? counted : nil }
    /// What Find's letters say of it as it is now: known at once for an empty Find and for
    /// plain text, else what was worked out for this expression; nil until that has come.
    private var check: ReplacementDraft.FindCheck? {
        draft.quickCheck ?? (checked?.query == query ? checked?.check : nil)
    }
    private var problem: ReplacementDraft.Problem? {
        if let check { return draft.problem(check, matches: current?.count) }
        // An expression not yet checked: what was wrong with the one before it stays under
        // Find for that moment, so the line does not blink while an expression is typed.
        return checked?.check.problem
    }

    /// The checkmark saves: nothing is wrong with the draft, and it is a new rule or a
    /// changed one. It does not wait for the count, which may take as long as the
    /// expression does (decision 121: no rule is refused for being slow).
    private var canSave: Bool {
        guard check != nil, problem == nil, !isSaving else { return false }
        return target.saved == nil || hasChanges
    }

    var body: some View {
        Form {
            Section {
                Picker("Kind", selection: $draft.kind) {
                    Text("Text Replacement").tag(ReplacementDraft.Kind.text)
                    Text("Pronunciation").tag(ReplacementDraft.Kind.pronunciation)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("replacementEditor.kind")
            } footer: {
                switch draft.kind {
                case .text:
                    Text("Changes the text of the whole book, on the page and read aloud. The book's file stays as it is.")
                case .pronunciation:
                    Text("Changes only how the text is read aloud.")
                }
            }

            Section {
                RuleTextField(
                    title: String(localized: "Find"), text: $draft.find, isMonospaced: draft.isRegex,
                    focusesWhenShown: target.saved == nil && target.draft.find.isEmpty
                )
                .accessibilityIdentifier("replacementEditor.find")
                Toggle("Regular Expression", isOn: $draft.isRegex)
                    .accessibilityIdentifier("replacementEditor.isRegex")
                Button {
                    isShowingGuide = true
                } label: {
                    Label("Learn About Regular Expressions", systemImage: "questionmark.circle")
                }
                .accessibilityIdentifier("replacementEditor.guide")
            } header: {
                Text("Find")
            } footer: {
                findFooter
            }

            Section {
                RuleTextField(title: replacementTitle, text: $draft.replacement, isMonospaced: draft.isRegex)
                    .accessibilityIdentifier("replacementEditor.replacement")
            } header: {
                Text(verbatim: replacementTitle)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    switch draft.kind {
                    case .text:
                        Text("Leave it empty to delete what is found. Extra spaces left behind are removed too.")
                    case .pronunciation:
                        Text("Leave it empty to skip what is found when reading aloud.")
                    }
                    if draft.isRegex {
                        Text("Use $1, $2 for the parts the expression's parentheses enclose.")
                    }
                }
            }

            Section {
                Toggle("Use This Replacement", isOn: $draft.isEnabled)
                    .accessibilityIdentifier("replacementEditor.isEnabled")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(target.saved == nil ? Text("New Replacement") : Text("Edit Replacement"))
        .navigationBarTitleDisplayMode(.inline)
        // With changes the back button is the editor's own, which asks first; hiding the
        // system one also turns off the swipe back, and the sheet can't be swiped away.
        .navigationBarBackButtonHidden(hasChanges || isSaving)
        .interactiveDismissDisabled(hasChanges || isSaving)
        .toolbar { toolbar }
        .navigationDestination(isPresented: $isShowingGuide) {
            // Try This fills this editor and comes back to it.
            ReplacementGuideView { example in
                draft = example.draft(appLanguage: ReplacementGuide.appLanguage)
                hasEditedFind = true
                isShowingGuide = false
            }
        }
        .onChange(of: draft.find) { hasEditedFind = true }
        .task(id: query) { await count(query) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if hasChanges || isSaving {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    isConfirmingDiscard = true
                } label: {
                    Label {
                        Text("Back")
                    } icon: {
                        // The system back chevron, at the bar's weight (as the voice editor's).
                        Image(uiImage: Self.backChevron)
                    }
                }
                .disabled(isSaving)
                .confirmationDialog(
                    "Are you sure you want to discard your changes?", isPresented: $isConfirmingDiscard,
                    titleVisibility: .visible
                ) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            ConfirmButton("Done", systemImage: "checkmark", action: save)
                .disabled(!canSave)
                .accessibilityIdentifier("replacementEditor.save")
        }
    }

    private static let backChevron = UIImage(
        systemName: "chevron.backward", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)
    )?.withRenderingMode(.alwaysTemplate) ?? UIImage()

    private var replacementTitle: String {
        switch draft.kind {
        case .text: String(localized: "Replace With", comment: "Replacement editor: the field with what a text replacement puts in place of what it finds.")
        case .pronunciation: String(localized: "Read As", comment: "Replacement editor: the field with how a pronunciation reads what it finds.")
        }
    }

    /// What is wrong with Find, else the count of its matches, else that it is kept as typed.
    @ViewBuilder
    private var findFooter: some View {
        if let problem, problem != .emptyFind || hasEditedFind {
            FailureLabel(text: ReplacementText.message(problem))
        } else if problem != nil {
            Text("Found exactly as typed, spaces included.")
        } else if let current {
            Text(Self.matches(current.count))
                .monospacedDigit()
        } else {
            Text("Counting matches…")
        }
    }

    /// Counts `query`'s matches in the chapter on screen once the fields have been still for
    /// `countDelay`, however long the matching takes. The task is canceled when the fields
    /// change or the editor goes, which stops the matching, and a count that comes after
    /// that is dropped. What the footer then says is announced: VoiceOver's focus is on the
    /// field.
    private func count(_ query: Query) async {
        guard let check = await findCheck(query) else { return }
        guard counted?.query != query else { return }
        try? await Task.sleep(for: Self.countDelay)
        guard !Task.isCancelled else { return }
        if let problem = check.problem {
            announce(ReplacementText.message(problem))
            return
        }
        // Counted as the rule would be saved; whether it is used does not matter to a count.
        let rule = draft.rule(id: target.id, bookID: bookID)
        let count = await model.services.matchCount(of: rule, bookID: bookID, chapterIndex: chapterIndex)
        guard !Task.isCancelled else { return }
        counted = Counted(query: query, count: count)
        if let problem = draft.problem(check, matches: count) {
            announce(ReplacementText.message(problem))
        } else {
            announce(String(Self.matches(count).characters))
        }
    }

    private static func matches(_ count: Int) -> AttributedString {
        count == 0
            ? AttributedString(localized: "No matches in this chapter")
            : AttributedString(localized: "^[\(count) match](inflect: true) in this chapter")
    }

    /// Only of what was typed or switched here: a rule just opened, or an empty Find not yet
    /// touched, is read as VoiceOver comes to it.
    private func announce(_ text: String) {
        let opened = Query(find: target.draft.find, isRegex: target.draft.isRegex, kind: target.draft.kind)
        guard hasEditedFind || query != opened else { return }
        guard !draft.find.isEmpty || hasEditedFind else { return }
        AccessibilityNotification.Announcement(text).post()
    }

    /// What the letters of `query`'s Find say of it: an expression's is worked out off the
    /// main actor, once, and kept in `checked`. Nil when the fields changed meanwhile.
    private func findCheck(_ query: Query) async -> ReplacementDraft.FindCheck? {
        if let quick = draft.quickCheck { return quick }
        if let checked, checked.query == query { return checked.check }
        let check = await Self.check(draft)
        guard !Task.isCancelled else { return nil }
        checked = Checked(query: query, check: check)
        return check
    }

    @concurrent
    private nonisolated static func check(_ draft: ReplacementDraft) async -> ReplacementDraft.FindCheck {
        draft.check()
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        let rule = draft.rule(id: target.id, bookID: bookID)
        Task {
            let isSaved = await replacements.save(rule)
            isSaving = false
            guard isSaved else { return }
            if let onSaved { onSaved() } else { dismiss() }
        }
    }
}
