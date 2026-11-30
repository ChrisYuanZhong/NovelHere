import CoreModel
import SwiftUI

/// The reader's appearance sheet (PLAN 10 sheets: reader appearance; PLAN 4.5 "Appearance"):
/// theme, font, text size, line and paragraph spacing, margins, first-line indent,
/// justification, page turn and keeping the screen on. The page turns are the three paged
/// ones and the two scrolling ones, Scroll (one chapter at a time) and Scroll (Infinite)
/// (every chapter joined): one picker, no separate switch (the owner's decision of
/// 2026-11-29).
///
/// It comes up at a medium detent with the page above it undimmed and still turning, so
/// every change shows on the page as it is made: each control hands the whole appearance to
/// the reader at once (`ReaderNavigating.setAppearance`), which lays out again in place and
/// saves it for every book. The sheet takes the page's light or dark, so its glass reads
/// over the page.
struct ReaderAppearanceSheet: View {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Theme") {
                    ThemeSwatchRow(reader: reader)
                    CustomColorPicker(reader: reader)
                    ThemePicturePicker(reader: reader)
                }
                Section {
                    NavigationLink {
                        ReaderFontList(reader: reader)
                    } label: {
                        LabeledContent("Font", value: ReaderFontName.of(reader.appearance.font, imported: model.importedFonts))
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
            }
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .readerSheetColorScheme(reader)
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
