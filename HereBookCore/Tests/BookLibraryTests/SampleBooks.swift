import CoreModel
import Foundation
import Testing
import TXTImport
import ZIPFoundation

// Books written for these tests: every text here is our own.

enum SampleText {
    /// A title page, then two chapters with headings.
    static let simplified = """
        山路
        作者：林间客

        第一章 归乡
        天还没有亮，船已经靠了岸。我提着箱子走上石阶，看见母亲站在门口等我。她问我路上冷不冷，我笑着摇了摇头。
        院子里的老槐树还在，只是比从前更弯了。邻家的孩子跑过来，躲在墙角偷偷地看我。

        第二章 旧屋
        老屋的墙上爬满了青苔，井早已干了。我在门槛上坐了很久，想起小时候在这里捉蟋蟀的夜晚。
        夜里下起雨来，雨声一直响到天明。母亲说，明天要把屋子卖给别人了。
        """

    /// The same story in traditional characters, for Big5.
    static let traditional = """
        山路
        作者：林間客

        第一章 歸鄉
        天還沒有亮，船已經靠了岸。我提著箱子走上石階，看見母親站在門口等我。她問我路上冷不冷，我笑著搖了搖頭。
        院子裡的老槐樹還在，只是比從前更彎了。鄰家的孩子跑過來，躲在牆角偷偷地看我。

        第二章 舊屋
        老屋的牆上爬滿了青苔，井早已乾了。我在門檻上坐了很久，想起小時候在這裡捉蟋蟀的夜晚。
        夜裡下起雨來，雨聲一直響到天明。母親說，明天要把屋子賣給別人了。
        """

    /// `simplified` with a third chapter: the "updated file" of a re-import.
    static let simplifiedUpdated = simplified + """


        第三章 远行
        第二天清早，我们搬上了船。母亲没有回头，我却一直望着岸上那棵老槐树，直到它看不见了。
        """

    static func data(_ text: String, _ encoding: String.Encoding) throws -> Data {
        try #require(text.data(using: encoding))
    }

    static let gb18030 = TXTEncoding.gb18030
    static let big5 = TXTEncoding.big5
    /// Plain Big5, as most Taiwanese files are; decoded as Big5-HKSCS (a superset).
    static let plainBig5 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
}

// MARK: - EPUB

/// Builds an EPUB (a ZIP archive with deflated entries) and writes it to a file.
struct EPUBArchiveBuilder {
    private(set) var entries: [(name: String, data: Data)] = []

    static let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """

    init(withContainer: Bool = true) {
        add("mimetype", "application/epub+zip")
        if withContainer { add("META-INF/container.xml", Self.containerXML) }
    }

    mutating func add(_ name: String, _ text: String) {
        add(name, data: Data(text.utf8))
    }

    /// Adds an entry, replacing one of the same name.
    mutating func add(_ name: String, data: Data) {
        entries.removeAll { $0.name == name }
        entries.append((name, data))
    }

    func archiveData() throws -> Data {
        let archive = try Archive(accessMode: .create)
        for entry in entries {
            let data = entry.data
            try archive.addEntry(
                with: entry.name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate,
                provider: { position, size in data.subdata(in: Int(position)..<Int(position) + size) })
        }
        return try #require(archive.data)
    }

    func write(to url: URL) throws -> URL {
        try archiveData().write(to: url)
        return url
    }
}

/// Breaks the deflate stream of one entry, so that reading it fails: the first byte of a
/// deflate block holds the block type, and flipping both its bits turns a fixed or dynamic
/// block into the reserved type or a stored block whose lengths do not match.
func damagingEntry(named name: String, in archive: Data) throws -> Data {
    var bytes = [UInt8](archive)
    let nameBytes = Array(name.utf8)
    // The first occurrence is the local file header (the central directory comes last).
    let nameOffset = try #require((0...(bytes.count - nameBytes.count)).first {
        bytes[$0..<$0 + nameBytes.count].elementsEqual(nameBytes)
    })
    let extraLength = Int(bytes[nameOffset - 2]) | Int(bytes[nameOffset - 1]) << 8
    bytes[nameOffset + nameBytes.count + extraLength] ^= 0b110
    return Data(bytes)
}

func xhtml(_ body: String, title: String = "") -> String {
    """
    <?xml version="1.0" encoding="utf-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
    <head><title>\(title)</title></head>
    <body>
    \(body)
    </body>
    </html>
    """
}

/// An EPUB 3 book: a cover page showing the cover image, a copyright page, a part page and
/// `chapterCount` chapters below it in a nested table of contents. Chapter 1 holds a picture;
/// chapters 2 and on are the same size.
enum SampleEPUB {
    static let title = "山路"
    static let coverPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("cover image body".utf8)
    static let pictureJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data("picture body".utf8)
    static let pictureName = "OEBPS/Images/picture.jpg"
    /// Spine positions.
    static let coverIndex = 0, copyrightIndex = 1, partIndex = 2, firstChapterIndex = 3

    static let chapterTitles = ["夜行", "雨夜", "归途", "晨雾", "旧友", "远方", "山顶", "溪边", "灯火"]

    static let paragraphs = [
        "山路很窄，两旁长满了野草。他背着竹篓，一步一步往上走。",
        "天色渐渐暗下来，远处传来几声鸟叫。他停下脚步，回头望了一眼山脚下的村子。",
        "村口的灯一盏一盏亮了。母亲大概又站在门口，等他回家吃饭。",
    ]

    static func chapterHeading(_ number: Int) -> String {
        "第\(number)章 \(chapterTitles[(number - 1) % chapterTitles.count])"
    }

    static func chapterBody(_ number: Int) -> String {
        let picture = number == 1 ? "<p><img src=\"../Images/picture.jpg\" alt=\"插图\"/></p>" : ""
        return "<h2>\(chapterHeading(number))</h2>\n" + paragraphs.map { "<p>\($0)</p>" }.joined(separator: "\n") + picture
    }

    static func builder(chapterCount: Int = 3, cover: Data = coverPNG) -> EPUBArchiveBuilder {
        let numbers = Array(1...chapterCount)
        let manifest = numbers.map {
            "<item id=\"c\($0)\" href=\"Text/c\($0).xhtml\" media-type=\"application/xhtml+xml\"/>"
        }.joined(separator: "\n")
        let spine = numbers.map { "<itemref idref=\"c\($0)\"/>" }.joined(separator: "\n")
        let opf = """
            <?xml version="1.0" encoding="utf-8"?>
            <package version="3.0" unique-identifier="uid" xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="uid">urn:uuid:7d1c2f0e-0000-4000-8000-000000000001</dc:identifier>
                <dc:title>\(title)</dc:title>
                <dc:creator>林间客</dc:creator>
                <dc:language>zh-CN</dc:language>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="cover-image" href="Images/cover.png" media-type="image/png" properties="cover-image"/>
                <item id="picture" href="Images/picture.jpg" media-type="image/jpeg"/>
                <item id="cover" href="Text/cover.xhtml" media-type="application/xhtml+xml"/>
                <item id="copyright" href="Text/copyright.xhtml" media-type="application/xhtml+xml"/>
                <item id="part" href="Text/part.xhtml" media-type="application/xhtml+xml"/>
                \(manifest)
              </manifest>
              <spine>
                <itemref idref="cover"/>
                <itemref idref="copyright"/>
                <itemref idref="part"/>
                \(spine)
              </spine>
            </package>
            """
        let navChapters = numbers.map {
            "<li><a href=\"Text/c\($0).xhtml\">\(chapterHeading($0))</a></li>"
        }.joined(separator: "\n")
        let nav = xhtml("""
            <nav epub:type="toc"><ol>
              <li><a href="Text/cover.xhtml">封面</a></li>
              <li><a href="Text/copyright.xhtml">版权信息</a></li>
              <li><a href="Text/part.xhtml">第一部 山中</a>
                <ol>
                \(navChapters)
                </ol>
              </li>
            </ol></nav>
            """, title: "目录")
        var builder = EPUBArchiveBuilder()
        builder.add("OEBPS/content.opf", opf)
        builder.add("OEBPS/nav.xhtml", nav)
        builder.add("OEBPS/Images/cover.png", data: cover)
        builder.add(pictureName, data: pictureJPEG)
        builder.add("OEBPS/Text/cover.xhtml", xhtml("<div><img src=\"../Images/cover.png\" alt=\"\"/></div>"))
        builder.add("OEBPS/Text/copyright.xhtml", xhtml("<h2>版权信息</h2><p>本书只供测试使用。</p>"))
        builder.add("OEBPS/Text/part.xhtml", xhtml("<h1>第一部 山中</h1><p>这一部写山里的日子。</p>"))
        for number in numbers {
            builder.add("OEBPS/Text/c\(number).xhtml", xhtml(chapterBody(number)))
        }
        return builder
    }

    /// `encryption.xml` that encrypts a chapter with AES: DRM (PLAN 4.3).
    static let encryptionXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                    xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData>
            <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
            <enc:CipherData><enc:CipherReference URI="OEBPS/Text/c1.xhtml"/></enc:CipherData>
          </enc:EncryptedData>
        </encryption>
        """
}
