import BookLibrary
import Listening
import CoreModel
import ListeningContracts
import SwiftUI

/// The reader's appearance sheet (PLAN 10 sheets: reader appearance; PLAN 4.5 "Appearance"):
/// theme, font, text size, line and paragraph spacing, margins, first-line indent,
/// justification, the book's own formatting (decision 70: Book Formatting, on unless turned
/// off), page turn and keeping the screen on. The page turns are the three paged
/// ones and the two scrolling ones, Scroll (one chapter at a time) and Scroll (Infinite)
/// (every chapter joined): one picker, no separate switch (the owner's decision of
/// 2026-11-29).
///
/// It comes up at a medium detent with the page above it undimmed and still turning, so
/// every change shows on the page as it is made: each control hands the whole appearance to
/// the reader at once (`ReaderNavigating.setAppearance`), which lays out again in place and
/// saves the shared settings globally and Book Formatting for this book. The sheet takes the page's light or dark, so its glass reads
/// over the page.
///
/// The theme section (design-2 §4.4): the five built-ins, which are read-only; My Themes
/// with the draft last; Page Color, Page Picture and Text Color, which change the theme on
/// the page. Changing a color or picture while a built-in is in effect makes a draft based on
/// it, held in memory (`AppModel.themeDraft`) and shown on the page; the sheet can't be
/// swiped away while there is one, and Done, or tapping another theme, asks for its name
/// first (`ThemeNameAlert`). A user theme is changed in place.
struct ReaderAppearanceSheet: View {
    let reader: ReaderModel
    @Binding var secondsPerPage: Double
    let bookLanguage: String?
    /// The bottom bar's width now: which of its buttons fit together (decision 145).
    let barWidth: CGFloat
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.systemColorScheme) private var systemColorScheme
    @State private var nameRequest: ThemeNameRequest?
    @State private var pdfFormattingAvailable = false
    @State private var presence = AppearanceSheetPresence()

    private var barPreference = ReaderBarPreference()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    themeSwatches
                    PageColorPicker()
                    ThemePicturePicker(sheet: presence)
                    TextColorPicker()
                } header: {
                    Text("Theme")
                } footer: {
                    themeFooter
                }
                Section {
                    NavigationLink {
                        ReaderFontList(reader: reader, bookLanguage: bookLanguage)
                    } label: {
                        LabeledContent {
                            fontValue
                        } label: {
                            Text("Font")
                        }
                    }
                    AppearanceStepper(
                        "Text Size", value: reader.appearanceSetting(\.fontSize), in: ReaderAppearance.fontSizeRange, step: 1,
                        shown: Self.number)
                    AppearanceStepper(
                        "Line Spacing", value: reader.appearanceSetting(\.lineSpacing), in: ReaderAppearance.lineSpacingRange,
                        step: 0.05, shown: Self.percent)
                    AppearanceStepper(
                        "Paragraph Spacing", value: reader.appearanceSetting(\.paragraphSpacing),
                        in: ReaderAppearance.paragraphSpacingRange, step: 0.1, shown: Self.percent)
                }
                Section {
                    AppearanceStepper(
                        "Margins", value: reader.appearanceSetting(\.horizontalMargin),
                        in: ReaderAppearance.horizontalMarginRange, step: 2, shown: Self.number)
                    Toggle("First-Line Indent", isOn: reader.appearanceSetting(\.indentsFirstLine))
                    Toggle("Justify", isOn: reader.appearanceSetting(\.justifies))
                }
                if reader.book?.format != .pdf || pdfFormattingAvailable {
                    Section {
                        Toggle(isOn: reader.appearanceSetting(\.showsBookFormatting)) {
                            Text(
                                "Book Formatting",
                                comment: "Appearance sheet: switch that draws the book's own formatting, its colors fitted to the theme, its sizes, alignment and set-off passages (decision 70; 原书样式).")
                        }
                    } footer: {
                        Text(
                            "Colors, sizes and set-off text from the book, fitted to the theme.",
                            comment: "Appearance sheet: footer under Book Formatting, what the switch draws (decision 70; 使用原书的颜色、字号和版式，并按主题调整，保持清晰易读。).")
                    }
                }
                if let book = reader.book, book.format == .pdf {
                    PDFContentsSetting(book: book, reader: reader).id(book.id)
                        .task(id: book.id) {
                            pdfFormattingAvailable = await model.services.library.offersBookFormatting(for: book)
                        }
                }
                Section {
                    Picker("Page Turn", selection: reader.appearanceSetting(\.pageTurn)) {
                        Text("Slide").tag(PageTurn.slide)
                        Text("Curl").tag(PageTurn.curl)
                        // Not "None": that key is 向后保留's 不保留.
                        Text("No Animation", comment: "Page turn style: the next page replaces this one without animation (无).")
                            .tag(PageTurn.none)
                        Text("Scroll", comment: "Page turn: the text scrolls vertically, one chapter at a time (滚动).")
                            .tag(PageTurn.scroll)
                        Text("Scroll (Infinite)", comment: "Page turn: every chapter joined into one continuous scroll (无限滚动).")
                            .tag(PageTurn.infiniteScroll)
                    }
                    Toggle("Keep Screen On", isOn: reader.appearanceSetting(\.keepsScreenOn))
                }
                Section {
                    Button {
                        reader.toggleAutoTurn()
                        if reader.autoTurning { leave(then: .close) }
                    } label: {
                        AutoTurnLabel(running: reader.autoTurning)
                    }
                    .disabled(!reader.autoTurning && !reader.canStartAutoTurn)
                    AppearanceStepper(
                        reader.appearance.pageTurn.scrolls ? "Seconds per Screen" : "Seconds per Page",
                        value: $secondsPerPage, in: 2...120, step: 1, shown: Self.number)
                } header: {
                    Text("Auto Page Turn")
                } footer: {
                    if reader.isPlayingHere {
                        Text("Pause listening to start Auto Page Turn.")
                    } else if reader.appearance.pageTurn.scrolls {
                        Text("Text scrolls continuously across chapters. Scrolling stops at the end of the book.")
                    } else {
                        Text("Each page turns after the selected time. Turn a page yourself to restart the timer.")
                    }
                }
                Section {
                    Toggle("Show Previous / Next Chapter Buttons", isOn: barPreference.chapterToggle(barWidth: barWidth))
                    Toggle("Show Auto Page Turn Button", isOn: barPreference.toggle(.autoTurn, barWidth: barWidth))
                    Toggle("Show Go Back / Go Forward Buttons", isOn: barPreference.toggle(.skipButtons, barWidth: barWidth))
                    Toggle("Show Headphone (Control Panel) Button", isOn: barPreference.toggle(.headphones, barWidth: barWidth))
                } header: {
                    Text("Bottom Bar")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if !ReaderBarButtons(options: ReaderBarButtons.allOptions).showsChapterButtons(barWidth: barWidth) {
                            Text(
                                "If there isn't enough room, the Previous / Next Chapter buttons turn off.",
                                comment: "Appearance sheet: footer under the bottom bar's switches, on a screen too narrow for all of its buttons (decision 145).")
                        }
                        Text("You can always swipe up on the playback controls at the bottom of the reader to open the player.")
                    }
                }
            }
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { leave(then: .close) }
                        // Esc on a hardware keyboard closes the sheet.
                        .keyboardShortcut(.cancelAction)
                }
            }
            .themeNameAlert($nameRequest, onSave: save, onDiscard: discard)
        }
        // SwiftUI can't ask on a swipe: while a draft waits for its name, Done is the way out.
        .interactiveDismissDisabled(model.themeDraft != nil)
        .onDisappear {
            // Closed some other way (the reader went): an unnamed draft is not kept, and a
            // picture still being taken in starts none.
            presence.isUp = false
            model.themeWrites.flush()
            model.discardThemeDraft()
        }
        .sheetDetents([.medium, .large])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        // Where it is a card in the middle of the screen (`SheetPlacement`), at its one
        // height, the page around it stays undimmed and turning too.
        .presentationBackgroundInteraction(.enabled(upThrough: SheetPlacement.shared.isCentered ? .large : .medium))
        .readerSheetColorScheme()
    }

    // MARK: - Themes

    private var systemIsDark: Bool { systemColorScheme == .dark }

    private var inEffect: ReaderTheme {
        model.themeInEffect(systemIsDark: systemIsDark)
    }

    @ViewBuilder
    private var themeSwatches: some View {
        ThemeSwatchRow(themes: ReaderTheme.named, inEffect: inEffect, onSelect: select)
        if !model.userThemes.isEmpty || model.themeDraft != nil {
            VStack(alignment: .leading, spacing: 4) {
                Text("My Themes", comment: "Appearance sheet: caption of the row of the user's own themes (我的主题).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ThemeSwatchRow(
                    themes: userThemes, draft: model.themeDraft, inEffect: inEffect,
                    onSelect: select,
                    onRename: { theme in
                        nameRequest = ThemeNameRequest(kind: .rename(id: theme.id), name: ThemeSwatchRow.title(of: .user(theme)))
                    },
                    onDelete: { model.deleteTheme(id: $0.id) })
            }
            .padding(.top, 4)
        }
    }

    /// The user's themes, the selected ones as edited in place (its write may be a moment
    /// behind).
    private var userThemes: [ReaderTheme] {
        model.userThemes.map { .user(model.readerAppearance.themes.userTheme(id: $0.id) ?? $0) }
    }

    /// What an edit does now, and whether the chosen text color is hard to read.
    private var themeFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let draft = model.themeDraft {
                Text(
                    "Unsaved theme based on \(ThemeSwatchRow.title(of: draft.base)). Tap Done to name it.",
                    comment: "Appearance sheet's theme footer while a theme is being made; the built-in it is made from (基于“纸张”的未保存主题。轻点“完成”为其命名。).")
            } else if let theme = inEffect.userTheme {
                Text(
                    "Changes are saved to “\(ThemeSwatchRow.title(of: .user(theme)))”.",
                    comment: "Appearance sheet's theme footer while a user theme is on the page: edits change it in place (更改会保存到“我的主题”。).")
            } else {
                Text(
                    "Changing a color or picture makes a new theme based on \(ThemeSwatchRow.title(of: inEffect)).",
                    comment: "Appearance sheet's theme footer while a built-in theme is on the page; its name (更改颜色或图片会基于“纸张”创建新主题。).")
            }
            if model.editedTheme(systemIsDark: systemIsDark)?.hasLowContrast == true {
                Text(
                    "Text may be hard to read on this page.",
                    comment: "Appearance sheet's theme footer when the chosen text color reads below 4.5:1 on the page (在此页面上，文字可能不易阅读。).")
            }
        }
    }

    /// A swatch tapped: with a draft, its name first.
    private func select(_ theme: ReaderTheme) {
        guard model.themeDraft == nil else { return leave(then: .select(theme)) }
        model.selectTheme(theme, isDark: systemIsDark)
    }

    /// Done or another theme: asks for the draft's name first, if there is one.
    private func leave(then action: ThemePendingAction) {
        if let draft = model.themeDraft {
            nameRequest = ThemeNameRequest(kind: .save(pending: action, base: draft.base), name: model.defaultThemeName())
        } else {
            run(action)
        }
    }

    private func save(_ request: ThemeNameRequest, name: String) {
        switch request.kind {
        case .save(let pending, _):
            model.saveThemeDraft(named: name, systemIsDark: systemIsDark)
            run(pending)
        case .rename(let id):
            model.renameTheme(id: id, to: name)
        }
    }

    private func discard(_ request: ThemeNameRequest) {
        guard case .save(let pending, _) = request.kind else { return }
        model.discardThemeDraft()
        run(pending)
    }

    private func run(_ action: ThemePendingAction) {
        switch action {
        case .close:
            model.themeWrites.flush()
            dismiss()
        case .select(let theme):
            model.selectTheme(theme, isDark: systemIsDark)
        }
    }

    // MARK: - Font

    /// The font's name, and under it "Not Downloaded" or "Unavailable" when the page can't
    /// use it now (design-2 §5.3).
    private var fontValue: some View {
        let font = reader.appearance.font
        return VStack(alignment: .trailing, spacing: 2) {
            Text(verbatim: ReaderFontName.of(font, imported: model.importedFonts))
            if let word = ReaderFontName.word(for: model.availability(of: font)) {
                Text(verbatim: word).font(.footnote)
            }
        }
    }

    /// Points, as a whole number (text size, margins).
    private static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    /// A spacing in em as a share of the text size: 0.45 em reads "45%".
    private static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}

extension ReaderNavigating {
    /// One member of the reader's appearance as a binding: setting it hands the reader the
    /// whole appearance with that member changed.
    func appearanceSetting<Value>(_ keyPath: WritableKeyPath<ReaderAppearance, Value>) -> Binding<Value> {
        Binding(
            get: { self.appearance[keyPath: keyPath] },
            set: { value in
                var appearance = self.appearance
                appearance[keyPath: keyPath] = value
                self.setAppearance(appearance)
            })
    }
}


/// Stored separately from the global reading appearance.
private struct PDFContentsSetting: View {
    let book: BookRecord
    @Environment(AppModel.self) private var model
    @AppStorage private var automatic: Bool
    @State private var hasBookmarks: Bool?

    let reader: ReaderModel

    init(book: BookRecord, reader: ReaderModel) {
        self.reader = reader
        self.book = book
        _automatic = AppStorage(wrappedValue: false, PDFContentsPreference.key(book.id))
    }

    var body: some View {
        Section {
            Toggle("Automatically Detect Table of Contents", isOn: hasBookmarks == false ? .constant(true) : $automatic)
                .disabled(hasBookmarks != true)
                .onChange(of: automatic) { Task { await reader.refreshPDFNavigation() } }
        } footer: {
            if hasBookmarks == false {
                Text("This PDF has no usable bookmarks. Its table of contents is detected automatically.")
            } else {
                Text("Use headings in this PDF instead of its bookmarks. If no headings are found, bookmarks are kept.")
            }
        }
        .task { hasBookmarks = await model.services.library.hasPDFBookmarks(book) }
    }
}
