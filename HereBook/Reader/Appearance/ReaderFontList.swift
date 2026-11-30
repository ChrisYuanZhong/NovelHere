import CoreModel
import Listening
import ReaderFonts
import SwiftUI
import UniformTypeIdentifiers

/// The reader's font (PLAN 4.5 "font family (system list, font picker, imported TTF/OTF)"),
/// pushed from the appearance sheet: the system font; the installed families that set
/// Chinese, as iOS lists them; any other installed family through the system's font
/// picker; and the user's imported fonts, with 导入字体 (TTF, OTF, TTC from Files) and a
/// swipe to delete one. Each name is shown in its own face, and choosing one sets it at
/// once on the page above.
///
/// A family picked in the system picker that is not in the short list stays listed while
/// it is the reader's font, so the choice in effect is always on the list.
struct ReaderFontList: View {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    @State private var families: [InstalledFontFamily] = []
    @State private var isPickingFamily = false
    @State private var isChoosingFile = false
    @State private var isImporting = false
    @State private var failure: Failure?

    var body: some View {
        List {
            Section {
                row(.system, name: Text("System Font"), sampleFontName: nil)
                ForEach(families) { family in
                    row(.family(family.name), name: Text(verbatim: family.displayName), sampleFontName: family.sampleFontName)
                }
                if let picked = pickedFamilyOutsideList {
                    row(.family(picked.name), name: Text(verbatim: picked.displayName), sampleFontName: picked.sampleFontName)
                }
                Button("Other Fonts…") { isPickingFamily = true }
            }
            Section {
                ForEach(shownImportedFonts) { font in
                    row(.imported(postScriptName: font.postScriptName), name: Text(verbatim: font.displayName), sampleFontName: font.postScriptName)
                }
                .onDelete { offsets in
                    let fonts = offsets.map { shownImportedFonts[$0] }
                    Task { await remove(fonts) }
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
                Text("TrueType or OpenType font files (TTF, OTF, TTC). Swipe left on a font to delete it.")
            }
        }
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.importedFonts) {
            families = await InstalledFontFamily.chinese(excluding: Set(model.importedFonts.map(\.familyName)))
        }
        .sheet(isPresented: $isPickingFamily) {
            SystemFontPicker(
                onPick: { name in
                    isPickingFamily = false
                    choose(.family(name))
                },
                onCancel: { isPickingFamily = false })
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
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
            }
        }
        // A choice in a list reads as text, not as a tinted button.
        .tint(.primary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

    /// The reader's family when it came from the system picker and the short list lacks it.
    private var pickedFamilyOutsideList: InstalledFontFamily? {
        guard case .family(let name) = reader.appearance.font, !families.contains(where: { $0.name == name }) else {
            return nil
        }
        return InstalledFontFamily(name: name)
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

    private struct Failure {
        var title: LocalizedStringKey
        var message: String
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
            String(localized: "iOS couldn't make this font available to HereBook.")
        case .removalFailed:
            String(localized: "The font's file couldn't be deleted.")
        }
    }
}
