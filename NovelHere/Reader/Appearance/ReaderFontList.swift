import CoreModel
import Listening
import ReaderFonts
import SwiftUI
import UniformTypeIdentifiers

/// The reader's font (PLAN 4.5 "font family (system list, font picker, imported TTF/OTF)";
/// design-2 §5.3), pushed from the appearance sheet:
/// - the system font;
/// - installed families and Apple's downloadable Chinese families, grouped by language;
/// - any other installed family through the system's font picker;
/// - the user's imported fonts, with 导入字体 (TTF, OTF, TTC, OTC from Files) and a swipe to
///   delete one.
///
/// Each name on the device is shown in its own face, and choosing one sets it at once on the
/// page above. The font in effect is always on the list: a family picked in the system
/// picker stays listed while it is the reader's font, and one that is gone says so ("Not
/// Downloaded" for Apple's, with its download, "Unavailable" for any other). The Apple
/// families downloaded before count as on the device while the launch makes them usable
/// again (decision 79): no download icon flashes.
struct ReaderFontList: View {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    let bookLanguage: String?
    @State private var sections = FontSections()
    @State private var isPickingFamily = false
    @State private var isChoosingFile = false
    @State private var isImporting = false
    @State private var failure: Failure?
    /// A swiped face whose file holds other shown faces (a TTC or OTC collection): they go
    /// together, so the swipe asks first.
    @State private var collectionRemoval: CollectionRemoval?

    var body: some View {
        List {
            Section {
                row(.system, name: Text("System Font"), sampleFontName: nil)
            }
            ForEach(sections.groups) { group in
                Section {
                    ForEach(group.rows) { familyRow($0) }
                } header: {
                    Text(verbatim: group.title)
                } footer: {
                    if group.rows.contains(where: { $0.download != nil }) {
                        Text(
                            "Apple fonts are downloaded the first time you choose one, then work offline.",
                            comment: "Font list: footer under downloadable fonts.")
                    }
                }
            }
            Section {
                if let picked = pickedFamilyOutsideList {
                    familyRow(picked)
                }
                Button("Other Fonts…") { isPickingFamily = true }
            } footer: {
                Text(
                    "Fonts installed by other apps can't be shown here yet. To use one, import its font file under Imported Fonts.",
                    comment: "Font list: footer of the Other Fonts row. Fonts from font apps need the paid Fonts capability; importing the file is the free way (design-2 §5.3, §5.6).")
            }
            Section {
                ForEach(shownImportedFonts) { font in
                    row(.imported(postScriptName: font.postScriptName), name: Text(verbatim: font.displayName), sampleFontName: font.postScriptName)
                        // Not `onDelete` or the destructive role: they take the row away at
                        // once, and a question on it with it (seen on iOS 27: the Appearance
                        // sheet went too).
                        .swipeActions(edge: .trailing) {
                            Button {
                                delete(font)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        // On the swiped font's row, so that on an iPad the question points at
                        // it, not at the list.
                        .confirmationDialog(
                            collectionRemoval.map { Text(Self.removalTitle(count: $0.going.count)) } ?? Text(verbatim: ""),
                            isPresented: isAskingToRemoveCollection(of: font),
                            titleVisibility: .visible, presenting: collectionRemoval
                        ) { removal in
                            Button(role: .destructive) {
                                Task { await remove(removal.swiped) }
                            } label: {
                                Text("Delete Fonts", comment: "Delete 3 Fonts?: the destructive button; deletes a font file and every font in it (删除字体).")
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: { removal in
                            Text(
                                "\(removal.going.map(\.displayName).formatted(.list(type: .and))) are in one file and are deleted together.",
                                comment: "Delete 3 Fonts?: the message; the names of the fonts in the swiped font's collection file (TTC or OTC).")
                        }
                }
                Button {
                    isChoosingFile = true
                } label: {
                    HStack {
                        Text("Import Font")
                        if isImporting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isImporting)
            } header: {
                Text("Imported Fonts")
            } footer: {
                Text("TrueType or OpenType font files (TTF, OTF, TTC, OTC). Swipe left on a font to delete it.")
            }
        }
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.fontDownloads.refreshForFontList() }
        .task(id: SectionsKey(bookLanguage: bookLanguage, importedFonts: model.importedFonts, generation: model.fontDownloads.generation)) {
            let installed = await InstalledFontFamily.available(
                excluding: Set(model.importedFonts.map(\.familyName)), matched: model.fontDownloads.matchedFamilies)
            guard !Task.isCancelled else { return }
            sections = FontSections(installed: installed, bookLanguage: bookLanguage)
        }
        .onChange(of: model.fontDownloads.failure) { _, failed in
            guard let failed else { return }
            model.fontDownloads.failure = nil
            failure = Failure(title: "Couldn't Download the Font", message: Self.message(for: failed.reason))
        }
        .onDisappear {
            // A download that fails while the list is not on screen just shows its icon again.
            model.fontDownloads.failure = nil
        }
        .sheet(isPresented: $isPickingFamily) {
            SystemFontPicker(
                onPick: { name in
                    isPickingFamily = false
                    choose(.family(name))
                },
                onCancel: { isPickingFamily = false })
                .withAppEnvironment(model)
        }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.font]) { result in
            guard case .success(let url) = result else { return }
            Task { await importFont(from: url) }
        }
        .alert(
            failure.map { Text($0.title) } ?? Text(verbatim: ""),
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
    }

    private func row(_ font: ReaderFont, name: Text, sampleFontName: String?) -> some View {
        let isSelected = reader.appearance.font == font
        return Button {
            choose(font)
        } label: {
            HStack {
                name
                    .font(sampleFontName.map { .custom($0, size: 17, relativeTo: .body) } ?? .body)
                Spacer()
                if isSelected { Checkmark() }
            }
        }
        // A choice in a list reads as text, not as a tinted button.
        .tint(.primary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// A family's row: on the device, a choice in its own face; else one of Apple's fonts to
    /// download, or a family that is gone.
    @ViewBuilder
    private func familyRow(_ family: FontRow) -> some View {
        if let sampleFontName = family.sampleFontName {
            row(.family(family.family), name: Text(verbatim: family.displayName), sampleFontName: sampleFontName)
        } else if let download = family.download {
            DownloadableFontRow(
                family: family.family, download: download, displayName: family.displayName,
                isSelected: reader.appearance.font == .family(family.family))
        } else {
            // The reader's family, gone from the system: named as stored ("Unavailable" once
            // the launch's match of it ended).
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: family.displayName)
                    if let word = ReaderFontName.word(for: model.availability(of: .family(family.family))) {
                        Text(verbatim: word).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Checkmark()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isSelected)
        }
    }

    /// The imported faces a reader would pick. A collection taken from a system's fonts can
    /// hold faces the system keeps for its own interface, named with a leading dot
    /// (".Hiragino Sans GB Interface W3"); they are left out, as iOS leaves them out of its
    /// own font lists.
    private var shownImportedFonts: [ImportedFont] {
        model.importedFonts.filter(Self.isShown)
    }

    private static func isShown(_ font: ImportedFont) -> Bool {
        !font.familyName.hasPrefix(".") && !font.postScriptName.hasPrefix(".")
    }

    /// A swiped font's Delete: at once for a file of its own; a collection's other faces go
    /// with it, so that asks first.
    private func delete(_ font: ImportedFont) {
        let going = Self.facesGoing(with: [font], among: shownImportedFonts)
        if going.count > 1 {
            collectionRemoval = CollectionRemoval(swiped: [font], going: going)
        } else {
            Task { await remove([font]) }
        }
    }

    /// Whether the collection question is up for a swipe on this font's row.
    private func isAskingToRemoveCollection(of font: ImportedFont) -> Binding<Bool> {
        Binding(
            get: { collectionRemoval?.swiped.first?.id == font.id },
            set: { if !$0 { collectionRemoval = nil } })
    }

    /// The shown faces a swipe deletes: the swiped ones and every other in their files (a
    /// collection's faces go with its file), in list order.
    static func facesGoing(with swiped: [ImportedFont], among shown: [ImportedFont]) -> [ImportedFont] {
        let files = Set(swiped.map(\.fileName))
        return shown.filter { files.contains($0.fileName) }
    }

    /// "Delete 3 Fonts?". Never fewer than two: one face alone is deleted without asking.
    static func removalTitle(count: Int) -> String {
        String(localized: "Delete \(count) Fonts?", comment: "Confirmation title when a swiped font is one of several in a collection file (TTC or OTC), all deleted with it; the number of fonts (删除 3 个字体？).")
    }

    /// The reader's family when the current sections lack it: picked in the system picker,
    /// or gone from the system. One that comes with a download of Apple's (STKaiti with
    /// Kaiti, decision 79) offers that download.
    private var pickedFamilyOutsideList: FontRow? {
        guard case .family(let name) = reader.appearance.font, !sections.contains(name) else { return nil }
        guard let family = InstalledFontFamily(name: name) else {
            return FontRow(
                family: name, displayName: ReaderFontName.of(.family(name), imported: []), sampleFontName: nil,
                download: AppleChineseFonts.catalogFamily(for: name))
        }
        return FontRow(family: name, displayName: family.displayName, sampleFontName: family.sampleFontName, download: nil)
    }

    private func choose(_ font: ReaderFont) {
        var appearance = reader.appearance
        appearance.font = font
        reader.setAppearance(appearance)
    }

    /// Copies the file in, registers it and sets its first face on the page: a font is
    /// imported to be read in.
    private func importFont(from url: URL) async {
        isImporting = true
        defer { isImporting = false }
        do throws(FontImportFailure) {
            let faces = try await model.services.importFont(from: url)
            await model.fontsChanged()
            if let first = faces.first(where: Self.isShown) { choose(.imported(postScriptName: first.postScriptName)) }
        } catch {
            failure = Failure(title: "Couldn't Import the Font", message: error.message(naming: model.importedFonts))
        }
    }

    /// Deletes the fonts' files; the facade sets the system font if one of them was in use.
    /// A collection's other faces go with the file.
    private func remove(_ fonts: [ImportedFont]) async {
        for font in fonts {
            do throws(FontImportFailure) {
                try await model.services.removeFont(font)
            } catch {
                failure = Failure(title: "Couldn't Delete the Font", message: error.message(naming: model.importedFonts))
            }
        }
        await model.fontsChanged()
    }

    private static func message(for reason: FontDownloadFailure) -> String {
        switch reason {
        case .connection:
            String(localized: "Check your internet connection and try again.", comment: "Message of the font download alert: a network error, or offline with no progress for 30 seconds (design-2 §5.3, decision 32).")
        case .wifiRequired:
            String(
                localized: "iOS downloads Apple fonts only over Wi-Fi. Connect to Wi-Fi and try again.",
                comment: "Message of the alert when one of Apple's fonts couldn't download while the iPhone had only cellular data: iOS downloads these fonts over Wi-Fi only (decision 32).")
        case .lowDataMode:
            String(
                localized: "iOS doesn't download Apple fonts in Low Data Mode. Turn off Low Data Mode and try again.",
                comment: "Message of the alert when one of Apple's fonts couldn't download while the network was in Low Data Mode, where iOS doesn't download these fonts (decision 32).")
        case .notFound, .other:
            String(localized: "iOS couldn't download this font.", comment: "Message of the alert when one of Apple's fonts couldn't download for a reason other than the connection.")
        }
    }

    private struct Failure {
        var title: LocalizedStringKey
        var message: String
    }

    private struct CollectionRemoval {
        var swiped: [ImportedFont]
        var going: [ImportedFont]
    }

    private struct SectionsKey: Equatable {
        var bookLanguage: String?
        var importedFonts: [ImportedFont]
        var generation: Int
    }
}

/// One family in the font list.
private struct FontRow: Identifiable, Equatable {
    let family: String
    let displayName: String
    /// The face its name is shown in; nil when the family is not on the device.
    let sampleFontName: String?
    /// One of Apple's fonts, not on the device: a tap downloads this catalog family (itself,
    /// or the one whose download brings it).
    let download: String?

    var id: String { family }
}

private struct FontSections: Equatable {
    struct Group: Identifiable, Equatable {
        let id: String
        let title: String
        let rows: [FontRow]
    }

    var groups: [Group] = []

    init() {}

    init(installed: [InstalledFontFamily], bookLanguage: String?) {
        let app = Bundle.main.preferredLocalizations.first ?? "en"
        let order = FontLanguageOrder(app: app, book: bookLanguage)
        let locale = Locale(identifier: app)
        var buckets: [String: [FontRow]] = [:]
        for family in installed {
            let key = order.group(script: family.script, languages: family.languages)
            buckets[key, default: []].append(FontRow(
                family: family.name, displayName: family.displayName, sampleFontName: family.sampleFontName, download: nil))
        }
        let onDevice = Set(installed.map(\.name))
        for font in AppleChineseFonts.all where !onDevice.contains(font.family) {
            let key = order.group(script: font.script, languages: [])
            buckets[key, default: []].append(FontRow(
                family: font.family, displayName: font.displayName, sampleFontName: nil, download: font.family))
        }
        groups = buckets.map { key, rows in
            let title = locale.localizedString(forIdentifier: key) ?? key
            return Group(id: key, title: title, rows: rows.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            })
        }.sorted { lhs, rhs in
            let left = order.rank(lhs.id)
            let right = order.rank(rhs.id)
            if left != right { return left < right }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    func contains(_ family: String) -> Bool {
        groups.contains { group in group.rows.contains { $0.family == family } }
    }
}

/// One of Apple's fonts not on the device: its catalog name in the body font and a download
/// icon; a tap starts the download, and a ring shows its progress and cancels it (design-2
/// §5.3). While an asset downloads the row gives its size (CoreText counts no bytes until
/// the asset is done, so the ring's fill waits for it); when the network keeps iOS from
/// downloading, the row says what it waits for and the ring dims (decision 32). When the
/// download finishes the font is chosen, unless another font was chosen meanwhile
/// (`AppModel.downloadFont`). While the launch makes a font downloaded before usable again
/// it shows no icon (decision 79); a tap then waits for that and chooses it.
private struct DownloadableFontRow: View {
    let family: String
    /// The catalog family whose download it takes: `family`, or Kaiti SC for STKaiti.
    let download: String
    let displayName: String
    /// The reader's font, not on the device: "Not Downloaded" under its name.
    let isSelected: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .downloading(let fraction) = model.fontDownloads.state(of: download) {
            let activity = model.fontDownloads.activity[download] ?? FontDownloadActivity()
            HStack {
                label(caption: Self.caption(for: activity))
                Spacer()
                Button {
                    model.fontDownloads.cancel(download)
                } label: {
                    // The 24-point ring in a 44-point target: a borderless button in a row
                    // takes touches on its label only.
                    FontDownloadRing(fraction: fraction, isWaiting: activity.wait != nil)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Cancel Download", comment: "VoiceOver label of the ring that shows a font's download and cancels it (取消下载)."))
                .accessibilityValue(
                    activity.wait.map { Text(verbatim: Self.caption(for: $0)) }
                        ?? Text(
                            "Downloading, \(Int((fraction * 100).rounded())) percent",
                            comment: "VoiceOver value of a font's download ring: the share downloaded (正在下载，42%)."))
            }
        } else if isPresent {
            Button {
                model.downloadFont(family)
            } label: {
                HStack {
                    label()
                    Spacer()
                    if isSelected { Checkmark() }
                }
            }
            .tint(.primary)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            Button {
                model.downloadFont(family)
            } label: {
                HStack {
                    label()
                    Spacer()
                    if isSelected { Checkmark() }
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.tint)
                        .imageScale(.large)
                        .accessibilityHidden(true)
                }
            }
            .tint(.primary)
            .accessibilityLabel(Text("Download \(displayName)", comment: "VoiceOver label of a font list row for one of Apple's fonts not on the device: a tap downloads it; the font's name (下载“宋体-简”)."))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    /// Downloaded before and being made usable again at launch (decision 79), or usable
    /// already while the list sets its rows again: no icon.
    private var isPresent: Bool {
        let fonts = model.fontDownloads
        return fonts.activating.contains(family) || fonts.activating.contains(download) || fonts.isUsable(family)
    }

    private func label(caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: displayName)
            if isSelected, !isPresent, let word = ReaderFontName.word(for: .notDownloaded) {
                Text(verbatim: word).font(.footnote).foregroundStyle(.secondary)
            }
            if let caption {
                Text(verbatim: caption).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// The line under a download's name: what it waits for, else the size while an asset
    /// downloads (decision 32).
    static func caption(for activity: FontDownloadActivity) -> String? {
        if let wait = activity.wait { return caption(for: wait) }
        guard activity.isTransferring, let total = activity.totalBytes else { return nil }
        let size = ByteCountText.string(total)
        return String(
            localized: "Downloading \(size)…",
            comment: "Font list: under a font while iOS downloads it; the download's size (正在下载 59 MB…). iOS reports no progress until the font's file is done, so this line says meanwhile that it is on its way (decision 32).")
    }

    /// What a download that makes no progress waits for, in plain words (decision 32).
    static func caption(for wait: FontDownloadWait) -> String {
        switch wait {
        case .wifi:
            String(
                localized: "Waiting for Wi-Fi. iOS downloads Apple fonts only over Wi-Fi.",
                comment: "Font list: under a font whose download makes no progress while the iPhone has only cellular data; iOS goes on once Wi-Fi is back (decision 32).")
        case .lowDataModeOff:
            String(
                localized: "Waiting for Low Data Mode to be turned off. iOS doesn't download Apple fonts in Low Data Mode.",
                comment: "Font list: under a font whose download makes no progress while the network is in Low Data Mode; iOS goes on once it is off (decision 32).")
        case .network:
            String(
                localized: "Waiting for a network connection.",
                comment: "Font list: under a font whose download makes no progress while the iPhone is offline (decision 32).")
        }
    }
}

/// A download's progress as a ring around a stop square: what the App Store shows, and a
/// determinate ring at every iOS version (a circular `ProgressView` with a value is a
/// spinner on some).
private struct FontDownloadRing: View {
    /// The filled part of the ring (no extra spinning arc: the owner, 2026-11-30; the row's
    /// "Downloading 66.1 MB…" line says a file is on its way while iOS reports no bytes).
    let fraction: Double
    /// The network keeps iOS from downloading: the ring is dimmed while the row says why.
    var isWaiting = false
    @ScaledMetric(relativeTo: .body) private var side = 24.0

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction, 0.03))
                .stroke(isWaiting ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.2), value: fraction)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(.tint)
                .frame(width: side * 0.3, height: side * 0.3)
        }
        .frame(width: side, height: side)
        .contentShape(.rect)
    }
}

/// The mark of the font in effect, in the primary color (see `ThemeSwatch`).
private struct Checkmark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }
}

extension FontImportFailure {
    /// `imported`: the fonts already there, to name the face a duplicate repeats.
    func message(naming imported: [ImportedFont]) -> String {
        switch self {
        case .unreadableFile:
            String(localized: "The file couldn't be read.")
        case .notAFont:
            String(localized: "This file isn't a TrueType or OpenType font.")
        case .duplicate(let postScriptName):
            String(
                localized:
                    "“\(imported.first { $0.postScriptName == postScriptName }?.displayName ?? postScriptName)” is already imported.")
        case .registrationFailed:
            String(localized: "iOS couldn't make this font available to NovelHere.")
        case .removalFailed:
            String(localized: "The font's file couldn't be deleted.")
        }
    }
}
