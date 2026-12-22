import CoreGraphics
import ReaderLayout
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

    /// The decoded pictures kept are a few pages' worth, whatever the page.
    @Test func thePicturesKeptFollowThePage() {
        let spec = PageSpec(size: CGSize(width: 200, height: 300), insets: PageInsets(top: 10, left: 10, bottom: 10, right: 10))
        // 180 by 300 points at 2x: 360 by 600 pixels of 4 bytes, for each page kept.
        #expect(ChapterTextLoader.pictureBytes(on: spec, scale: 2) == 360 * 600 * 4 * ChapterTextLoader.keptPicturePages)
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
