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
}
