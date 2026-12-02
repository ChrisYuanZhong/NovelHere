import Foundation
import Testing
@testable import MOBIImport

@Suite struct KindleLinkTests {
    @Test func readsTheLinksOfKF8Text() throws {
        #expect(KindleLink.embedNumber("kindle:embed:000A?mime=image/jpg") == 10)
        #expect(KindleLink.embedNumber("KINDLE:EMBED:0010") == 32)
        #expect(KindleLink.embedNumber("kindle:embed:00W1") == nil)
        #expect(KindleLink.embedNumber("images/cover.jpg") == nil)
        #expect(KindleLink.flowNumber("kindle:flow:0002?mime=text/css") == 2)
        #expect(KindleLink.mimeType("kindle:flow:0002?mime=Text/CSS") == "text/css")
        #expect(KindleLink.mimeType("kindle:flow:0002") == nil)
        let position = try #require(KindleLink.position("kindle:pos:fid:000H:off:00000000VV"))
        #expect(position.fragment == 17 && position.offset == 1023)
        #expect(KindleLink.position("kindle:pos:fid:000H") == nil)
        #expect(KindleLink.base32("VVVVVVVVVVVVV") == nil)   // 13 digits
    }

    @Test func namesResources() {
        #expect(MOBIResourceName("image:12") == .image(record: 12))
        #expect(MOBIResourceName("flow:3") == .flow(3))
        #expect(MOBIResourceName("flow:0") == nil)
        #expect(MOBIResourceName("image:-1") == nil)
        #expect(MOBIResourceName("OEBPS/cover.jpg") == nil)
        #expect(MOBIResourceName.image(record: 7).name == "image:7")
    }

    @Test func recognizesImageRecords() {
        #expect(ImageSignature.isImage(FixtureImages.png()))
        #expect(ImageSignature.isImage(FixtureImages.jpeg()))
        #expect(ImageSignature.isImage(Array("GIF89a".utf8)))
        #expect(ImageSignature.isImage(Array("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)))
        #expect(!ImageSignature.isImage(Array("FONT".utf8)))
        #expect(!ImageSignature.isImage(Array("RESC".utf8)))
        #expect(!ImageSignature.isImage([]))
    }
}
