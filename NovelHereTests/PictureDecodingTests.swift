import CoreGraphics
import Testing
@testable import NovelHere

/// A book's picture is decoded at the size it is drawn, not the screen's.
struct PictureDecodingTests {
    @Test func aPictureIsDecodedAtTheSizeItIsDrawn() {
        // An illustration across the column of an iPhone 17 (362 points) at 3x.
        #expect(ChapterTextLoader.decodedPixels(drawing: CGSize(width: 362, height: 253), scale: 3, limit: 2_622) == 1_086)
        // A full-page picture: its height decides.
        #expect(ChapterTextLoader.decodedPixels(drawing: CGSize(width: 295, height: 737.4), scale: 3, limit: 2_622) == 2_213)
        // Never past the screen's longer side, never nothing.
        #expect(ChapterTextLoader.decodedPixels(drawing: CGSize(width: 2_000, height: 900), scale: 3, limit: 2_622) == 2_622)
        #expect(ChapterTextLoader.decodedPixels(drawing: .zero, scale: 3, limit: 2_622) == 1)
    }

    /// A theme's thumbnail fills a square: its picture's short side is the one that has to.
    @Test func aThumbnailsShortSideFillsItsSquare() {
        #expect(ThemePicturePicker.thumbnailLongSide(filling: 84, width: 1_000, height: 1_000) == 84)
        #expect(ThemePicturePicker.thumbnailLongSide(filling: 84, width: 1_000, height: 2_000) == 168)
        #expect(ThemePicturePicker.thumbnailLongSide(filling: 84, width: 2_000, height: 1_000) == 168)
        // A panorama is held to four times the square.
        #expect(ThemePicturePicker.thumbnailLongSide(filling: 84, width: 10_000, height: 1_000) == 336)
        // A size that could not be read.
        #expect(ThemePicturePicker.thumbnailLongSide(filling: 84, width: 0, height: 0) == 84)
    }
}
