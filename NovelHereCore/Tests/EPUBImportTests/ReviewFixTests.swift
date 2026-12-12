import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// A one-chapter EPUB 2 book whose pieces tests replace.
enum MiniBook {
    static func opf(href: String = "c1.xhtml") -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <package version="2.0" unique-identifier="id" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">mini</dc:identifier><dc:title>Mini</dc:title><dc:language>zh</dc:language>
          </metadata>
          <manifest><item id="c1" href="\(href)" media-type="application/xhtml+xml"/></manifest>
          <spine><itemref idref="c1"/></spine>
        </package>
        """
    }

    static func builder(chapter: Data = Data(xhtml(body: "<p>正文。</p>").utf8)) -> EPUBBuilder {
        var builder = EPUBBuilder()
        builder.add("OEBPS/content.opf", opf())
        builder.add("OEBPS/c1.xhtml", data: chapter)
        return builder
    }

    static func open(_ archive: Data) throws -> EPUBBook {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nh-epub-fix-\(UUID().uuidString).epub")
        try archive.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try EPUBBook(url: url)
    }
}

/// Edits of the raw ZIP bytes that no ZIP library would write.
enum ZIPPatch {
    private static func littleEndian(_ data: Data, at offset: Int, bytes: Int) -> Int {
        (0..<bytes).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << (8 * $1) }
    }

    /// Sets the uncompressed size that the central directory claims for `name`.
    static func claimingSize(_ size: UInt32, for name: String, in archive: Data) throws -> Data {
        var data = archive
        let nameBytes = Array(name.utf8)
        var offset = 0
        var patched = false
        while offset + 46 <= data.count {
            guard data[offset] == 0x50, data[offset + 1] == 0x4B, data[offset + 2] == 0x01, data[offset + 3] == 0x02 else {
                offset += 1
                continue
            }
            let nameLength = littleEndian(data, at: offset + 28, bytes: 2)
            if Array(data[offset + 46..<offset + 46 + nameLength]) == nameBytes {
                for index in 0..<4 { data[offset + 24 + index] = UInt8((size >> (8 * UInt32(index))) & 0xFF) }
                patched = true
            }
            offset += 46 + nameLength
        }
        try #require(patched)
        return data
    }

    /// Replaces every occurrence of an ASCII stand-in (in entry names) by other bytes of the same length.
    static func replacingName(_ placeholder: String, with bytes: [UInt8], in archive: Data) throws -> Data {
        let needle = Data(placeholder.utf8)
        try #require(needle.count == bytes.count)
        var data = archive
        var found = 0
        var search = data.startIndex..<data.endIndex
        while let range = data.range(of: needle, in: search) {
            data.replaceSubrange(range, with: bytes)
            found += 1
            search = range.upperBound..<data.endIndex
        }
        try #require(found == 2)   // local header and central directory
        return data
    }
}

@Suite struct ArchiveSizeLimitTests {
    @Test func anEntryThatInflatesBeyondItsClaimedSizeIsRefused() throws {
        // 300 KB of text whose header says 1,000 bytes.
        let chapter = Data(xhtml(body: "<p>" + String(repeating: "很长的正文。", count: 16_000) + "</p>").utf8)
        let honest = try #require(try MiniBook.builder(chapter: chapter).write().contentsAndRemove())
        let lying = try ZIPPatch.claimingSize(1_000, for: "OEBPS/c1.xhtml", in: honest)

        let book = try MiniBook.open(lying)
        #expect(throws: BookImportError.malformed("entry larger than declared: OEBPS/c1.xhtml")) {
            try book.resource(named: "OEBPS/c1.xhtml")
        }
        #expect(throws: BookImportError.self) { try book.chapter(at: 0) }
        // The honest file reads fine.
        #expect(try MiniBook.open(honest).chapter(at: 0).text.utf16.count == 96_000)
    }

    @Test func aContentDocumentOverTheDocumentLimitIsRefusedButAnImageThatSizeIsNot() throws {
        // 33 MiB of spaces compress to a few kilobytes.
        let huge = Data(repeating: 0x20, count: EPUBArchive.maxDocumentSize + 1024 * 1024)
        var builder = MiniBook.builder(chapter: huge)
        builder.add("OEBPS/big.png", data: huge)
        let url = try builder.write()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? .max < 1_000_000)

        let book = try EPUBBook(url: url)
        #expect(throws: BookImportError.tooLarge(limitBytes: EPUBArchive.maxDocumentSize)) { try book.chapter(at: 0) }
        #expect(try book.resource(named: "OEBPS/big.png").count == huge.count)

        // The limit itself is counted while inflating, not taken from the header.
        let archive = try EPUBArchive(url: url)
        #expect(throws: BookImportError.self) { try archive.data(named: "OEBPS/big.png", limit: 4096) }
        #expect(try archive.data(named: "mimetype", limit: 4096) == Data("application/epub+zip".utf8))
    }

    /// One document under the cap, listed in the spine again and again, is refused as too
    /// large before anything is inflated.
    @Test func aSpineOverTheTotalCapIsTooLarge() throws {
        var builder = MiniBook.builder()
        let repeated = String(repeating: "<itemref idref=\"c1\"/>", count: 10)
        builder.add("OEBPS/content.opf", MiniBook.opf().replacingOccurrences(of: "<itemref idref=\"c1\"/>", with: repeated))
        let honest = try #require(try builder.write().contentsAndRemove())
        let size = UInt32(EPUBBook.maxSpineSize / 10 + 1)
        let large = try ZIPPatch.claimingSize(size, for: "OEBPS/c1.xhtml", in: honest)
        #expect(throws: BookImportError.tooLarge(limitBytes: EPUBBook.maxSpineSize)) { try MiniBook.open(large) }
        let fine = try ZIPPatch.claimingSize(UInt32(EPUBBook.maxSpineSize / 10), for: "OEBPS/c1.xhtml", in: honest)
        #expect(throws: Never.self) { try MiniBook.open(fine) }
    }

    @Test func aHugeClaimedSizeDoesNotReserveMemoryUpFront() throws {
        let honest = try #require(try MiniBook.builder().write().contentsAndRemove())
        let lying = try ZIPPatch.claimingSize(UInt32(EPUBArchive.maxDocumentSize - 1), for: "OEBPS/c1.xhtml", in: honest)
        // Fewer bytes than declared: the CRC check of the unzip library or ours rejects it, or
        // the text is simply read; either way nothing crashes and no 32 MiB buffer is needed.
        let book = try MiniBook.open(lying)
        _ = try? book.chapter(at: 0)
    }
}

private extension URL {
    func contentsAndRemove() throws -> Data? {
        defer { try? FileManager.default.removeItem(at: self) }
        return try Data(contentsOf: self)
    }
}

@Suite struct ArchiveNameTests {
    @Test(arguments: [TextEncodings.gb18030, TextEncodings.big5])
    func entryNamesInALegacyChineseEncodingAreFound(encoding: String.Encoding) throws {
        // Packed by a tool that wrote the name in the system code page; the OPF is UTF-8.
        let name = "第一章"
        let bytes = Array(try #require(name.data(using: encoding)))
        let placeholder = String(repeating: "Q", count: bytes.count)
        var builder = EPUBBuilder()
        builder.add("OEBPS/content.opf", MiniBook.opf(href: "\(name).xhtml"))
        builder.add("OEBPS/\(placeholder).xhtml", xhtml(body: "<p>夜色深沉。</p>"))
        let plain = try #require(try builder.write().contentsAndRemove())
        let book = try MiniBook.open(try ZIPPatch.replacingName(placeholder, with: bytes, in: plain))
        #expect(book.chapterCount == 1)
        #expect(try book.chapter(at: 0).text == "夜色深沉。")
    }

    @Test func containerAndRightsFilesAreFoundWhateverTheirCase() throws {
        var rights = MiniBook.builder()
        rights.add("META-INF/Rights.xml", "<rights/>")
        #expect(throws: BookImportError.drmProtected) { try rights.open() }

        var encryption = MiniBook.builder()
        encryption.add("meta-inf/ENCRYPTION.XML", DRMFixture.encryption(["http://www.w3.org/2001/04/xmlenc#aes256-cbc"]))
        #expect(throws: BookImportError.drmProtected) { try encryption.open() }

        var apple = MiniBook.builder()
        apple.add("META-INF/SINF.xml", "<sinf/>")
        #expect(throws: BookImportError.drmProtected) { try apple.open() }

        // A container written with backslashes, like the content entries next to it.
        var backslashes = EPUBBuilder(withContainer: false)
        backslashes.add("META-INF\\container.xml", EPUBBuilder.containerXML)
        backslashes.add("OEBPS\\content.opf", MiniBook.opf())
        backslashes.add("OEBPS\\c1.xhtml", xhtml(body: "<p>正文。</p>"))
        #expect(try backslashes.open().chapter(at: 0).text == "正文。")
    }
}

enum DRMFixture {
    static func encryption(_ algorithms: [String]) -> String {
        let entries = algorithms.map {
            """
            <enc:EncryptedData><enc:EncryptionMethod Algorithm="\($0)"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/c1.xhtml"/></enc:CipherData></enc:EncryptedData>
            """
        }.joined()
        return """
            <?xml version="1.0"?>
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">\(entries)</encryption>
            """
    }
}

@Suite struct ContentEncodingAndEntityTests {
    static let gbk = TextEncodings.encoding(.GBK_95)

    private func convert(_ data: Data) throws -> ConvertedDocument {
        try #require(ContentConverter.convert(data) { "res:" + $0 })
    }

    @Test func charsetDeclaredOnlyInAMetaElement() throws {
        let page = """
            <html xmlns="http://www.w3.org/1999/xhtml"><head>
            <meta http-equiv="Content-Type" content="text/html; charset=gbk"/><title>标题</title></head>
            <body><p>夜色深沉，少年站在山巅之上。&nbsp;完</p><p>第二段</p></body></html>
            """
        let document = try convert(try #require(page.data(using: Self.gbk)))
        #expect(document.text == "夜色深沉，少年站在山巅之上。 完\n第二段")
        #expect(document.documentTitle == "标题")

        // HTML5 form, tag soup.
        let soup = "<html><head><meta charset=GB2312><title>t</title></head><body><p>第一段<p>第二段</body></html>"
        #expect(try convert(try #require(soup.data(using: Self.gbk))).text == "第一段\n第二段")
    }

    @Test func legacyBytesWithNoDeclarationAtAll() throws {
        let page = "<html><body><p>夜色深沉，少年站在山巅之上。</p></body></html>"
        #expect(try convert(try #require(page.data(using: Self.gbk))).text == "夜色深沉，少年站在山巅之上。")
    }

    /// Every Big5 byte pair is also a GB18030 one: Big5 that declares nothing is told from
    /// GB18030 by what its characters are, as a TXT book's encoding is, not read as GB18030.
    @Test func big5WithNoDeclarationIsNotReadAsGB18030() throws {
        let text = "這是一本用繁體中文寫的小說。從前有一座山，山裡有一座廟，廟裡有個老和尚在給小和尚講故事。他們說話的聲音很輕，像風吹過樹葉。"
        let page = "<html><body><p>\(text)</p></body></html>"
        #expect(try convert(try #require(page.data(using: TextEncodings.big5))).text == text)
        // Characters only Big5-HKSCS has.
        let hongKong = "佢哋喺度傾偈，講咗好耐都未講完。今日天氣好好，我哋一齊去飲茶啦。"
        let hkscs = "<html><body><p>\(hongKong)</p></body></html>"
        #expect(try convert(try #require(hkscs.data(using: TextEncodings.big5HKSCS))).text == hongKong)
        // Simplified Chinese in GB18030 stays GB18030.
        let simplified = "这是一本用简体中文写的小说。从前有一座山，山里有一座庙，庙里有个老和尚在给小和尚讲故事。"
        let gb = "<html><body><p>\(simplified)</p></body></html>"
        #expect(try convert(try #require(gb.data(using: TextEncodings.gb18030))).text == simplified)
    }

    @Test func declaredAndUTF8DocumentsAreLeftAlone() throws {
        let declared = "<?xml version=\"1.0\" encoding=\"gbk\"?><html><body><p>夜色深沉。</p></body></html>"
        #expect(try convert(try #require(declared.data(using: Self.gbk))).text == "夜色深沉。")
        // UTF-8 text with a wrong meta charset is still UTF-8.
        let wrong = "<html><head><meta charset=\"gbk\"/></head><body><p>夜色深沉。</p></body></html>"
        #expect(try convert(Data(wrong.utf8)).text == "夜色深沉。")
        let utf16 = Data([0xFF, 0xFE]) + (try #require("<html><body><p>夜色。</p></body></html>".data(using: .utf16LittleEndian)))
        #expect(try convert(utf16).text == "夜色。")
    }

    /// The encoding an XML declaration names holds when the document overflows it (a GBK
    /// character in a gb2312 document) or is not well-formed (the HTML parser reads it too).
    @Test func aDeclaredLegacyEncodingHoldsForOverflowAndBrokenMarkup() throws {
        let overflow = "<?xml version=\"1.0\" encoding=\"gb2312\"?><html><body><p>第一章 中文镕</p></body></html>"
        #expect(try convert(try #require(overflow.data(using: Self.gbk))).text == "第一章 中文镕")
        let broken = "<?xml version=\"1.0\" encoding=\"GBK\"?><html><body><p>夜色深沉。<br>少年站着。</p></body></html>"
        #expect(try convert(try #require(broken.data(using: Self.gbk))).text == "夜色深沉。\n少年站着。")
        let big5 = "<?xml version=\"1.0\" encoding=\"big5\"?><html><body><p>夜色深沉。<br>少年站著。</p></body></html>"
        #expect(try convert(try #require(big5.data(using: TextEncodings.big5))).text == "夜色深沉。\n少年站著。")
    }

    @Test func aRecoveredParseFullOfReplacementCharactersLosesToACleanOne() throws {
        // Bytes that are neither UTF-8 nor GBK (a truncated sequence), with a meta charset the
        // HTML parser understands: whichever result has fewer U+FFFD wins.
        var data = try #require("<html><head><meta charset=\"gbk\"></head><body><p>夜色深沉，少年站在山巅之上。".data(using: Self.gbk))
        data.append(contentsOf: [0xFF, 0xFF])
        data.append(Data("</p></body></html>".utf8))
        let text = try convert(data).text
        #expect(text.hasPrefix("夜色深沉，少年站在山巅之上。"))
    }

    @Test(arguments: ["", "<?xml version=\"1.0\" encoding=\"utf-8\"?>", "<?xml version='1.0' encoding='UTF-8'?>"])
    func oneDamagedByteDoesNotCostTheRestOfAUTF8Chapter(declaration: String) throws {
        var data = Data((declaration + "<html><body><p>夜色深沉，少年站在山巅之上，望着远方的灯火。他知道，这一去便再也回不来了。").utf8)
        data.append(contentsOf: [0xE4, 0xBD])   // a character cut in half
        data.append(Data("</p><p>第二段。</p></body></html>".utf8))
        // Not read as GBK, and not as Latin-1 from the damaged byte on.
        #expect(try convert(data).text == "夜色深沉，少年站在山巅之上，望着远方的灯火。他知道，这一去便再也回不来了。\u{FFFD}\n第二段。")
    }

    @Test func entitiesFromTheDocumentsOwnDTDAreText() throws {
        let document = try convert(Data("""
            <?xml version="1.0"?>
            <!DOCTYPE html [
              <!ENTITY hero "林弦">
              <!ENTITY place "东海 &amp; 西山">
              <!ENTITY markup "<b>粗体</b>">
              <!ENTITY nested "&hero;&hero;">
            ]>
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>&hero;走了&nbsp;过来，到了&place;。[&markup;][&nested;]</p></body></html>
            """.utf8))
        #expect(document.text == "林弦走了 过来，到了东海 & 西山。[][]")
    }

    @Test func entityTextIsBoundedPerDocument() throws {
        // 1,000-character entity used 2,000 times: 2 MB if expanded without a limit.
        let big = String(repeating: "长", count: 1_000)
        let body = String(repeating: "&big;", count: 2_000)
        let document = try convert(Data("""
            <?xml version="1.0"?>
            <!DOCTYPE html [<!ENTITY big "\(big)">]>
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>开头\(body)结尾</p></body></html>
            """.utf8))
        #expect(document.text.hasPrefix("开头长"))
        #expect(document.text.hasSuffix("结尾"))
        #expect(document.text.utf16.count <= ContentConverter.entityTextBudget + 4)
    }
}

/// Counts TCP connections made to a local port.
final class ConnectionCounter {
    let port: UInt16
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0 && listen(descriptor, 16) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { close(descriptor) }

    /// Connections that arrived since the last call. Completed handshakes wait in the backlog.
    func drain() -> Int {
        var count = 0
        // A finished handshake can take a moment to show up in the accept queue.
        var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        _ = poll(&waiting, 1, 300)
        while true {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return count }
            close(client)
            count += 1
        }
    }
}

@Suite struct ExternalAccessTests {
    @Test func theCounterSeesAConnection() throws {
        // The check below is only worth something if the counter works.
        let counter = try ConnectionCounter()
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = counter.port.bigEndian
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(connected == 0)
        #expect(counter.drain() == 1)
    }

    @Test func noDTDOrEntityIsFetchedFromTheNetworkOrFromDisk() throws {
        let counter = try ConnectionCounter()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nh-xxe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secret = directory.appendingPathComponent("secret.txt")
        try Data("TOP-SECRET".utf8).write(to: secret)
        let localDTD = directory.appendingPathComponent("local.dtd")
        try Data("<!ENTITY fromdtd \"DTD-WAS-LOADED\">".utf8).write(to: localDTD)
        let remote = "http://127.0.0.1:\(counter.port)"

        // A remote DTD, a remote parameter entity, a remote general entity and a local-file one.
        let overNetwork = try convert("""
            <?xml version="1.0"?>
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "\(remote)/remote.dtd" [
              <!ENTITY file SYSTEM "\(secret.absoluteString)">
              <!ENTITY net SYSTEM "\(remote)/entity.txt">
              <!ENTITY % param SYSTEM "\(remote)/param.ent">
              %param;
            ]>
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>before &file;&net;&fromdtd; after</p></body></html>
            """)
        #expect(overNetwork.text == "before after")

        // A DTD on disk that defines an entity the body uses.
        let fromDisk = try convert("""
            <?xml version="1.0"?>
            <!DOCTYPE html SYSTEM "\(localDTD.absoluteString)">
            <html xmlns="http://www.w3.org/1999/xhtml"><body><p>before &fromdtd; after</p></body></html>
            """)
        #expect(fromDisk.text == "before after")

        // The HTML parser path as well.
        _ = try convert("<!DOCTYPE html SYSTEM \"\(remote)/html.dtd\"><p>One<p>Two<img src=\"\(remote)/pixel.png\">")

        #expect(counter.drain() == 0)
    }
}
