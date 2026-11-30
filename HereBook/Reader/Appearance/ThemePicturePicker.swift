import CoreModel
import ImageIO
import Listening
import PhotosUI
import SwiftUI
import UIKit

/// A picture of the user's behind the text (PLAN 4.5 "custom ... image"), picked from the
/// photo library with the system picker (out of process: no photo-library permission is
/// asked). The picture is handed to the facade, which keeps a copy scaled to the screen
/// with its average color (`importThemeImage`), and becomes the page of a user theme at
/// once (`UserTheme.withPage`): the facade removes a picture no theme and no appearance
/// names. While it is the theme's page, the row shows a thumbnail of it.
struct ThemePicturePicker: View {
    let reader: any ReaderNavigating
    @Environment(AppModel.self) private var model
    @State private var item: PhotosPickerItem?
    @State private var isImporting = false
    @State private var thumbnail: UIImage?
    @State private var failure: String?
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var thumbnailSide = 28.0

    var body: some View {
        // The picker builds its label off the main actor: it gets the row's values, not the view.
        let label = PictureRowLabel(
            isImporting: isImporting, thumbnail: pictureInEffect == nil ? nil : thumbnail, isSelected: pictureInEffect != nil,
            thumbnailSide: thumbnailSide)
        PhotosPicker(selection: $item, matching: .images) { label }
        // A choice among the themes, not a link: it reads as the rows above it do.
        .tint(.primary)
        .disabled(isImporting)
        .accessibilityAddTraits(pictureInEffect != nil ? .isSelected : [])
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
            thumbnail = await Self.thumbnail(at: url, maxPixels: Int(thumbnailSide * 3))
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

    private var pictureInEffect: ThemeImage? {
        reader.appearance.theme?.picture
    }

    /// Reads the picked photo, hands it to the facade through a temporary file (the facade
    /// takes a file, as it would from Files) and sets it as the theme.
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
            // The selected user theme takes the picture, or the unnamed custom theme while a
            // built-in is in effect (`UserTheme.withPage`).
            let theme = UserTheme.withPage(.image(image), in: reader.appearance, systemIsDark: colorScheme == .dark)
            var appearance = reader.appearance
            appearance.theme = .user(theme)
            reader.setAppearance(appearance)
            await model.services.saveUserTheme(theme)
        } catch {
            failure = error.message
        }
    }

    /// A small copy of the stored picture for the row, decoded off the main actor.
    @concurrent
    private nonisolated static func thumbnail(at url: URL, maxPixels: Int) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// The picture row: its name, a spinner while a picture is taken in, the thumbnail of the
/// picture in effect and its checkmark.
private struct PictureRowLabel: View {
    let isImporting: Bool
    let thumbnail: UIImage?
    let isSelected: Bool
    let thumbnailSide: Double

    var body: some View {
        HStack {
            Text("Custom Picture")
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
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundStyle(.primary)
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
            String(localized: "This file isn't a picture HereBook can show.")
        }
    }
}
