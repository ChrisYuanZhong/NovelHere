import CoreModel
import ImageIO
import Listening
import PhotosUI
import ReaderLayout
import SwiftUI
import UIKit

/// A picture of the user's behind the text (design-2 §4.4 "Page Picture", PLAN 4.5 "custom
/// ... image"), picked from the photo library with the system picker (out of process: no
/// photo-library permission is asked). The picture is handed to the facade, which keeps a
/// copy scaled to the screen with its average color and holds it (`importThemeImage`), and
/// becomes the page of the theme on the page at once (`AppModel.editTheme`): the draft's, or
/// the selected user theme's, written at once; while a built-in is in effect a draft based on
/// it starts. A draft's picture is let go when the draft is discarded or its page replaced.
/// While the page is a picture, the row shows a thumbnail of it.
struct ThemePicturePicker: View {
    /// Whether the sheet that holds this row is still up: a picture taken in after it went
    /// is let go, or it would start a draft that no sheet could name or discard.
    let sheet: AppearanceSheetPresence
    @Environment(AppModel.self) private var model
    @Environment(\.systemColorScheme) private var systemColorScheme
    @State private var item: PhotosPickerItem?
    @State private var isImporting = false
    @State private var thumbnail: UIImage?
    @State private var failure: String?
    @ScaledMetric(relativeTo: .body) private var thumbnailSide = 28.0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // The picker builds its label off the main actor: it gets the row's values, not the view.
        let label = PictureRowLabel(
            isImporting: isImporting, thumbnail: pictureInEffect == nil ? nil : thumbnail, thumbnailSide: thumbnailSide)
        PhotosPicker(selection: $item, matching: .images) { label }
        // An editor of the theme, like the color rows above it: it reads as they do.
        .tint(.primary)
        // The thumbnail, which VoiceOver does not read, said in words.
        .accessibilityValue(
            pictureInEffect == nil
                ? Text("No picture", comment: "Appearance sheet: VoiceOver value of Page Picture when the page has no picture (无图片).")
                : Text("Picture chosen", comment: "Appearance sheet: VoiceOver value of Page Picture when the page shows a picture (已选图片)."))
        .disabled(isImporting)
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            item = nil
            Task { await use(picked) }
        }
        .task(id: pictureInEffect) {
            guard let pictureInEffect, let url = model.services.themeImageURL(pictureInEffect) else {
                thumbnail = nil
                return
            }
            thumbnail = await Self.thumbnail(at: url, filling: Int((thumbnailSide * displayScale).rounded(.up)))
        }
        .alert(
            "Couldn't Use the Picture",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
    }

    /// The picture of the theme on the page (the draft's, or the selected user theme's).
    private var pictureInEffect: ThemeImage? {
        model.themeInEffect(systemIsDark: systemColorScheme == .dark).picture
    }

    /// Reads the picked photo, hands it to the facade through a temporary file (the facade
    /// takes a file, as it would from Files) and sets it as the page.
    private func use(_ picked: PhotosPickerItem) async {
        isImporting = true
        defer { isImporting = false }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            guard let data = try await picked.loadTransferable(type: Data.self) else { throw ThemeImageFailure.unreadableFile }
            try data.write(to: file)
        } catch {
            failure = ThemeImageFailure.unreadableFile.message
            return
        }
        do throws(ThemeImageFailure) {
            let image = try await model.services.importThemeImage(from: file)
            guard sheet.isUp else {
                await model.services.releaseThemeImage(image)
                return
            }
            model.editTheme(systemIsDark: systemColorScheme == .dark, writesNow: true) { $0.page = .image(image) }
        } catch {
            failure = error.message
        }
    }

    /// A small copy of a stored picture (this row's thumbnail, a swatch) that fills a square
    /// of `side` pixels, decoded off the main actor; with a `palette`, under the veil the
    /// page has for it (`ThemePictureVeil`), for text on top.
    @concurrent
    nonisolated static func thumbnail(at url: URL, filling side: Int, palette: ReaderPalette? = nil) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longSide = thumbnailLongSide(
            filling: side, width: properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
            height: properties?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: palette.map { ThemePictureVeil.veiled(thumbnail, palette: $0) } ?? thumbnail)
    }

    /// The long side to decode a picture at so that its short side fills `side` pixels:
    /// ImageIO limits the long side alone, which left a tall picture's width blurry. At most
    /// four times `side`, so a panorama's thumbnail stays small.
    nonisolated static func thumbnailLongSide(filling side: Int, width: Int, height: Int) -> Int {
        let short = min(width, height)
        guard short > 0 else { return side }
        let ratio = min(Double(max(width, height)) / Double(short), 4)
        return Int((Double(side) * ratio).rounded(.up))
    }
}

/// Whether the appearance sheet is still up, read by work that outlives its views (a picture
/// still being taken in when the sheet is swiped away or closed with Done). Not observed.
@MainActor
final class AppearanceSheetPresence {
    var isUp = true
}

/// The picture row: its name, a spinner while a picture is taken in, and the thumbnail of
/// the page's picture.
private struct PictureRowLabel: View {
    let isImporting: Bool
    let thumbnail: UIImage?
    let thumbnailSide: Double

    var body: some View {
        HStack {
            Text("Page Picture", comment: "Appearance sheet: the row that picks a photo for the page of the theme on the page (页面图片).")
            Spacer()
            if isImporting {
                ProgressView()
            } else if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: thumbnailSide, height: thumbnailSide)
                    .clipShape(.rect(cornerRadius: 6))
                    .accessibilityHidden(true)
            }
        }
    }
}

extension ThemeImageFailure {
    var message: String {
        switch self {
        case .unreadableFile:
            String(localized: "The picture couldn't be read.")
        case .notAnImage:
            String(localized: "This file isn't a picture NovelHere can show.")
        }
    }
}
