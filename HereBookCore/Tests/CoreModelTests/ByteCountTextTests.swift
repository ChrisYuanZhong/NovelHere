import CoreModel
import Testing

/// Sizes read as numbers of kilobytes or more, as Settings → iPhone Storage shows them:
/// nothing stored is "0 KB", not "Zero KB".
struct ByteCountTextTests {
    @Test func nothingStoredIsZeroKilobytes() {
        #expect(ByteCountText.string(Int64(0)) == "0 KB")
        #expect(ByteCountText.string(0) == "0 KB")
        #expect(!ByteCountText.string(0).localizedCaseInsensitiveContains("zero"))
    }

    @Test func sizesAreNeverInBytes() {
        #expect(ByteCountText.string(Int64(512)) == "1 KB")
        #expect(ByteCountText.string(Int64(390_000)) == "390 KB")
        #expect(ByteCountText.string(Int64(324_000_000)) == "324 MB")
        #expect(ByteCountText.string(Int64(2_400_000_000)) == "2.4 GB")
    }

    @Test func aNegativeCountIsZero() {
        #expect(ByteCountText.string(Int64(-5)) == "0 KB")
    }
}
