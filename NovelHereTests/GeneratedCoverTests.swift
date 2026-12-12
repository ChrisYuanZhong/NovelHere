import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ImageIO
import Testing
@testable import NovelHere

/// Decision 117: the cover drawn for a book without one. Its color comes from the title and
/// the author alone and keeps the text readable; its text is set whole, balanced and inside
/// the frame at every size the app shows it.
struct GeneratedCoverTests {
    // MARK: - Color

    @Test func everyColorKeepsTheTextAtAA() {
        for color in GeneratedCover.palette {
            #expect(ReaderPalette.contrast(GeneratedCover.ink, color) >= 4.5, "\(color)")
        }
        #expect(Set(GeneratedCover.palette).count == GeneratedCover.palette.count)
    }

    /// The same book always gets the same color, on every launch and device: these are
    /// pinned, so a change of the hash or the palette's order shows here.
    @Test func theColorIsFixedByTitleAndAuthor() {
        #expect(GeneratedCover(title: "Aesop's Fables", author: "Aesop").paletteIndex == 6)
        #expect(GeneratedCover(title: "朱自清散文两篇", author: "朱自清").paletteIndex == 7)
        #expect(GeneratedCover(title: "Alice's Adventures in Wonderland", author: "Lewis Carroll").paletteIndex == 11)
        #expect(GeneratedCover(title: "A Title With No Author", author: nil).paletteIndex == 9)
    }

    /// A re-import that reads the title with other white space, case or width keeps the color.
    @Test func whiteSpaceCaseAndWidthDoNotChangeTheColor() {
        let book = GeneratedCover(title: "The Old Man and the Sea", author: "Ernest Hemingway")
        let variants = [
            GeneratedCover(title: "  The Old Man\nand  the Sea ", author: "Ernest  Hemingway"),
            GeneratedCover(title: "THE OLD MAN AND THE SEA", author: "ernest hemingway"),
            GeneratedCover(title: "Ｔｈｅ Ｏｌｄ Ｍａｎ ａｎｄ ｔｈｅ Ｓｅａ", author: "Ernest Hemingway"),
        ]
        for variant in variants {
            #expect(variant.identity == book.identity)
            #expect(variant.paletteIndex == book.paletteIndex)
        }
        #expect(variants[0].title == "The Old Man and the Sea")
        #expect(GeneratedCover(title: "AB", author: "C").identity != GeneratedCover(title: "A", author: "BC").identity)
    }

    @Test func anEmptyAuthorIsNone() {
        #expect(GeneratedCover(title: "故乡", author: nil).author == nil)
        #expect(GeneratedCover(title: "故乡", author: "").author == nil)
        #expect(GeneratedCover(title: "故乡", author: " \n ").author == nil)
        #expect(GeneratedCover(title: "故乡", author: " 鲁迅 ").author == "鲁迅")
    }

    /// Over many books every color is used about as often: within a fifth of the mean, and
    /// the counts pass a chi-squared test at 0.1% (11 degrees of freedom: 31.26).
    @Test func theColorsAreWellDistributed() {
        var counts = Array(repeating: 0, count: GeneratedCover.palette.count)
        var books: [GeneratedCover] = []
        for number in 1...800 {
            books.append(GeneratedCover(title: "Book \(number)", author: "Author \(number % 37)"))
            books.append(GeneratedCover(title: "第\(number)卷", author: nil))
            books.append(GeneratedCover(title: "Volume \(number): A Story", author: "作者\(number)"))
        }
        for book in books { counts[book.paletteIndex] += 1 }
        let mean = Double(books.count) / Double(counts.count)
        for count in counts {
            #expect(abs(Double(count) - mean) < mean * 0.2, "\(counts)")
        }
        let chiSquared = counts.reduce(0) { $0 + pow(Double($1) - mean, 2) / mean }
        #expect(chiSquared < 31.26, "\(counts)")
    }

    @Test func aChineseJapaneseOrKoreanTitleIsSetInTheSystemFont() {
        #expect(GeneratedCover(title: "Aesop's Fables", author: "Aesop").face == .serif)
        #expect(GeneratedCover(title: "Война и мир", author: nil).face == .serif)
        #expect(GeneratedCover(title: "The Analects", author: "孔子").face == .serif)
        #expect(GeneratedCover(title: "朱自清散文两篇", author: "朱自清").face == .sans)
        #expect(GeneratedCover(title: "Python编程", author: nil).face == .sans)
        #expect(GeneratedCover(title: "ノルウェイの森", author: nil).face == .sans)
        #expect(GeneratedCover(title: "채식주의자", author: nil).face == .sans)
    }

    // MARK: - Layout

    /// The boxes the app draws in, with their screens' scales: the library's row, the mini
    /// player, 听书's card and the full player (on 3x and 2x screens), and Now Playing's
    /// picture.
    nonisolated static let boxes: [(size: CGSize, scale: CGFloat)] = [
        (CGSize(width: 48, height: 68), 3), (CGSize(width: 20, height: 30), 3), (CGSize(width: 42.67, height: 64), 3),
        (CGSize(width: 146.67, height: 220), 3), (CGSize(width: 146.67, height: 220), 2),
        (GeneratedCover.nowPlayingPixelSize, 1), (CoverThumbnail.pixelSize, 1),
    ]

    nonisolated static let books: [GeneratedCover] = [
        GeneratedCover(title: "Aesop's Fables", author: "Aesop"),
        GeneratedCover(title: "朱自清散文两篇", author: "朱自清"),
        GeneratedCover(title: "Alice's Adventures in Wonderland", author: "Lewis Carroll"),
        GeneratedCover(title: "A Title With No Author", author: nil),
        GeneratedCover(title: "论语", author: "孔子"),
        GeneratedCover(title: "凡人修仙传之仙界篇第一卷：飞升灵界与真仙之路漫漫长", author: "忘语"),
        GeneratedCover(
            title: "The Life and Strange Surprizing Adventures of Robinson Crusoe, of York, Mariner",
            author: "Daniel Defoe"),
        GeneratedCover(title: "Moby-Dick; or, The Whale", author: "Herman Melville"),
        GeneratedCover(title: "哈利·波特与魔法石", author: "J.K. 罗琳"),
    ]

    static func layout(_ cover: GeneratedCover, _ box: (size: CGSize, scale: CGFloat)) -> GeneratedCoverLayout {
        GeneratedCoverLayout(cover: cover, size: box.size, pixelScale: box.scale, fonts: GeneratedCoverFonts.system)
    }

    /// Every line inside the column, every baseline inside the frame, the rule between the
    /// title and the author; no word cut and nothing cut off.
    @Test(arguments: books)
    func theTextStaysInsideTheFrame(_ cover: GeneratedCover) throws {
        for box in Self.boxes {
            let layout = Self.layout(cover, box)
            let width = box.size.width
            let inset = width * GeneratedCoverLayout.Measure.frameInset
            #expect(!layout.cutsAWord, "\(cover.title) at \(box.size)")
            #expect(!layout.isTruncated, "\(cover.title) at \(box.size)")
            #expect(layout.title.count >= 1)
            for line in layout.title + layout.author {
                #expect(line.width <= width * GeneratedCoverLayout.Measure.column + 0.01, "\(cover.title) at \(box.size)")
                #expect(abs(line.origin.x + line.width / 2 - width / 2) < 0.01)
                #expect(line.origin.y > inset && line.origin.y < box.size.height - inset, "\(cover.title) at \(box.size)")
            }
            if cover.author == nil {
                #expect(layout.rule == nil && layout.author.isEmpty)
            } else {
                let rule = try #require(layout.rule)
                #expect(rule.minY > layout.title.last!.origin.y)
                #expect(rule.maxY < layout.author.first!.origin.y)
                #expect((1...2).contains(layout.author.count))
                #expect(layout.authorSize! < layout.titleSize!)
            }
        }
    }

    /// The lines are balanced: Chinese ones about one length, and no line is one short word
    /// left alone ("in" under "Adventures").
    @Test func theLinesAreBalanced() {
        let box = (size: GeneratedCover.nowPlayingPixelSize, scale: CGFloat(1))
        let chinese = Self.layout(GeneratedCover(title: "朱自清散文两篇", author: "朱自清"), box)
        let lengths = chinese.title.map { CTLineGetStringRange($0.line).length }
        #expect(lengths.count == 2)
        #expect(lengths.max()! - lengths.min()! <= 1, "\(lengths)")

        let alice = Self.layout(GeneratedCover(title: "Alice's Adventures in Wonderland", author: "Lewis Carroll"), box)
        let widest = alice.title.map(\.width).max()!
        #expect(alice.title.count >= 2)
        #expect(alice.title.map(\.text).joined(separator: " ") == "Alice's Adventures in Wonderland")
        for line in alice.title where line.width < widest * 0.4 {
            #expect(line.text.contains(" "), "\(line.text)")
        }
        // A 17-character Chinese title in four lines of whole words: 4, 4, 5, 4, not 5, 5, 5, 2.
        let long = Self.layout(GeneratedCover(title: "海边灯塔守望人的四季笔记与潮汐札记", author: "欧阳明月"), box)
        let counts = long.title.map(\.text.count)
        #expect(counts.count >= 3)
        #expect(counts.max()! - counts.min()! <= 1, "\(long.title.map(\.text))")
        #expect(long.title.map(\.text).joined() == "海边灯塔守望人的四季笔记与潮汐札记")
    }

    /// A hyphen is a place to break only when the words between spaces don't fit two sizes
    /// down; Chinese closing punctuation never starts a line nor opening punctuation ends
    /// one; a name's middle dot stays with both names; Thai breaks between its words.
    @Test(arguments: boxes.indices)
    func linesBreakWhereTheLanguageAllows(_ boxIndex: Int) {
        let box = Self.boxes[boxIndex]
        let moby = Self.layout(GeneratedCover(title: "Moby-Dick; or, The Whale", author: nil), box)
        #expect(moby.title.allSatisfy { !$0.text.hasSuffix("-") }, "\(moby.title.map(\.text))")

        let chinese = Self.layout(GeneratedCover(title: "凡人修仙传之仙界篇第一卷：飞升灵界《真仙》之路，漫漫长", author: nil), box)
        for line in chinese.title {
            #expect(!"：，》".contains(line.text.first!), "\(line.text)")
            #expect(!"《".contains(line.text.last!), "\(line.text)")
        }
        let name = Self.layout(GeneratedCover(title: "哈利·波特与魔法石", author: "J.K. 罗琳"), box)
        #expect(name.title.allSatisfy { !$0.text.hasPrefix("·") && !$0.text.hasSuffix("·") }, "\(name.title.map(\.text))")

        let thai = Self.layout(GeneratedCover(title: "แฮร์รี่ พอตเตอร์กับศิลาอาถรรพ์", author: nil), box)
        #expect(!thai.cutsAWord && !thai.isTruncated)
        #expect(thai.title.map(\.text).joined().replacingOccurrences(of: " ", with: "") == "แฮร์รี่พอตเตอร์กับศิลาอาถรรพ์")
    }

    /// Chinese and Japanese titles break between the words the system finds, alike in every
    /// box: the bundled sample is "朱自清 / 散文两篇", never "朱自清散 / 文两篇"; of lines as
    /// even, the longer come first.
    @Test func chineseAndJapaneseTitlesBreakBetweenWords() {
        let pinned: [(GeneratedCover, [String])] = [
            (GeneratedCover(title: "朱自清散文两篇", author: "朱自清"), ["朱自清", "散文两篇"]),
            (
                GeneratedCover(title: "海边灯塔守望人的四季笔记与潮汐札记", author: "欧阳明月、司马青山"),
                ["海边灯塔", "守望人的", "四季笔记与", "潮汐札记"]
            ),
            (GeneratedCover(title: "ノルウェイの森", author: "村上春樹"), ["ノルウェイ", "の森"]),
        ]
        for (cover, lines) in pinned {
            for box in Self.boxes {
                #expect(Self.layout(cover, box).title.map(\.text) == lines, "\(cover.title) at \(box.size)")
            }
        }
        for title in ["关于北方海岸灯塔与守望人的一部完全不可靠的历史札记", "凡人修仙传之仙界篇第一卷：飞升灵界与真仙之路漫漫长"] {
            let words = Self.wordBoundaries(of: title)
            for box in Self.boxes {
                var offset = 0
                for line in Self.layout(GeneratedCover(title: title, author: nil), box).title {
                    #expect(words.contains(offset), "\(line.text) at \(box.size)")
                    offset += line.text.utf16.count
                }
            }
        }
    }

    /// A title of a character or two is the cover's subject: set larger than the largest
    /// size, up to `shortTitleLargest`. One as wide as "Emma" or "一年" keeps the largest.
    @Test func aVeryShortTitleIsSetLarger() {
        for box in Self.boxes {
            let width = box.size.width
            let ceiling = width * GeneratedCoverLayout.Measure.shortTitleLargest
            for title in ["Q", "雪"] {
                #expect(Self.layout(GeneratedCover(title: title, author: "Ada Fern"), box).titleSize == ceiling)
            }
            for title in ["🌙", "Up"] {
                let size = Self.layout(GeneratedCover(title: title, author: nil), box).titleSize!
                #expect(size > width * GeneratedCoverLayout.Measure.titleSizes(.serif).largest * 1.3, "\(title)")
                #expect(size <= ceiling)
            }
            #expect(
                Self.layout(GeneratedCover(title: "Emma", author: "Jane Austen"), box).titleSize
                    == width * GeneratedCoverLayout.Measure.titleSizes(.serif).largest)
            #expect(
                Self.layout(GeneratedCover(title: "一年", author: nil), box).titleSize
                    == width * GeneratedCoverLayout.Measure.titleSizes(.sans).largest)
        }
    }

    /// The title is at least 1.3 times the author's size, when one long word or a long title
    /// must be small too: the author is set smaller then, and only then.
    @Test func theTitleStaysLargerThanTheAuthor() {
        let covers =
            Self.books + [
                GeneratedCover(title: "Incomprehensibilities", author: "Bartholomew Montgomery-Fitzwilliam III"),
                GeneratedCover(title: Array(repeating: "Lorem ipsum dolor sit amet", count: 40).joined(separator: " "), author: "Ada Fern"),
            ]
        for cover in covers where cover.author != nil {
            for box in Self.boxes {
                let layout = Self.layout(cover, box)
                let ratio = layout.titleSize! / layout.authorSize!
                #expect(ratio >= GeneratedCoverLayout.Measure.titleOverAuthor - 0.001, "\(cover.title) at \(box.size)")
            }
        }
        let box = (size: GeneratedCover.nowPlayingPixelSize, scale: CGFloat(1))
        let aesop = Self.layout(GeneratedCover(title: "Aesop's Fables", author: "Aesop"), box)
        #expect(aesop.authorSize == box.size.width * GeneratedCoverLayout.Measure.authorSizes(.serif).largest)
        let word = Self.layout(covers[covers.count - 2], box)
        #expect(word.authorSize! < box.size.width * GeneratedCoverLayout.Measure.authorSizes(.serif).largest)
    }

    /// A title or an author longer than a cover could show (a file's may be any length) is
    /// shortened first, after a word, with an ellipsis, and then set in a few milliseconds:
    /// a 5,000-character title took seconds before.
    @Test func aVeryLongTitleIsShortenedFirst() {
        let sentence = "The Life and Strange Surprizing Adventures of Robinson Crusoe, of York, Mariner"
        let long = GeneratedCover(
            title: Array(repeating: sentence, count: 65).joined(separator: " "),
            author: String(repeating: "Daniel Defoe ", count: 100))
        #expect(long.title.utf16.count <= GeneratedCover.longestTitle + 1)
        #expect(long.title.hasSuffix("\u{2026}"))
        let words = Set(sentence.split(separator: " ").map(String.init))
        #expect(words.contains(String(long.title.dropLast().split(separator: " ").last ?? "")), "\(long.title.suffix(20))")
        #expect(long.author!.utf16.count <= GeneratedCover.longestAuthor + 1)
        #expect(long.author!.hasSuffix("Defoe\u{2026}"))
        // No spaces: cut at the limit.
        let chinese = GeneratedCover(title: String(repeating: "大明王朝一五六六", count: 700), author: nil)
        #expect(chinese.title.utf16.count == GeneratedCover.longestTitle + 1)
        // At the limit, whole; a character of a thousand combining marks is not let in.
        let exact = String(repeating: "a", count: GeneratedCover.longestTitle)
        #expect(GeneratedCover(title: exact, author: nil).title == exact)
        #expect(GeneratedCover(title: "Title e" + String(repeating: "\u{301}", count: 1_000), author: nil).title == "Title\u{2026}")

        _ = Self.layout(Self.books[0], Self.boxes[0])
        let elapsed = ContinuousClock().measure {
            for box in Self.boxes {
                #expect(Self.layout(long, box).isTruncated)
                #expect(Self.layout(chinese, box).isTruncated)
            }
        }
        #expect(elapsed < .milliseconds(500), "\(elapsed)")
    }

    /// A short title is set large, a long one smaller; neither below the smallest size.
    @Test func theTitleShrinksToFit() {
        let box = (size: GeneratedCover.nowPlayingPixelSize, scale: CGFloat(1))
        let width = box.size.width
        let short = Self.layout(GeneratedCover(title: "Emma", author: "Jane Austen"), box)
        #expect(short.titleSize == width * GeneratedCoverLayout.Measure.titleSizes(.serif).largest)
        #expect(short.title.count == 1)
        let long = Self.layout(Self.books[6], box)
        #expect(long.titleSize! < short.titleSize!)
        #expect(long.titleSize! >= width * GeneratedCoverLayout.Measure.titleSizes(.serif).smallest)
    }

    /// A title too long even at the smallest size ends with an ellipsis, after a whole word;
    /// a word wider than the column there is the only one cut.
    @Test func aTitleTooLongEndsWithAnEllipsis() throws {
        let box = (size: CGSize(width: 48, height: 68), scale: CGFloat(3))
        let long = Self.layout(
            GeneratedCover(title: Array(repeating: "Lorem ipsum dolor sit amet", count: 40).joined(separator: " "), author: "A"),
            box)
        #expect(long.isTruncated)
        #expect(!long.cutsAWord)
        let last = try #require(long.title.last)
        #expect(last.width <= box.size.width * GeneratedCoverLayout.Measure.column + 0.01)
        // After a whole word.
        let words = Set("Lorem ipsum dolor sit amet".split(separator: " ").map(String.init))
        #expect(last.text.hasSuffix("\u{2026}"))
        #expect(words.contains(String(last.text.dropLast().split(separator: " ").last ?? "")), "\(last.text)")
        for line in long.title {
            #expect(line.origin.y < box.size.height - box.size.width * GeneratedCoverLayout.Measure.frameInset)
        }

        // An author too long for two lines ends the same way.
        let author = Self.layout(
            GeneratedCover(
                title: "Moby-Dick",
                author: "Herman Melville, with an Introduction and Notes by a Very Learned Editor of Some Renown"),
            (GeneratedCover.nowPlayingPixelSize, 1))
        #expect(author.author.count == 2)
        #expect(author.isTruncated && !author.cutsAWord)
        #expect(author.author.last!.text.hasSuffix("\u{2026}"))

        let word = Self.layout(GeneratedCover(title: String(repeating: "Wonderland", count: 6), author: nil), box)
        #expect(word.cutsAWord)
        for line in word.title {
            #expect(line.width <= box.size.width * GeneratedCoverLayout.Measure.column + 0.01)
        }
    }

    /// The frame and the rule are at least a pixel wide and on the grid at every size.
    @Test func theHairlinesAreWholePixels() throws {
        let cover = GeneratedCover(title: "论语", author: "孔子")
        for box in Self.boxes {
            let layout = Self.layout(cover, box)
            let pixels = layout.hairline * box.scale
            #expect(pixels >= 1 && pixels == pixels.rounded(), "\(box.size)")
            let rule = try #require(layout.rule)
            let top = rule.minY * box.scale
            #expect(abs(top - top.rounded()) < 0.001, "\(box.size)")
        }
        #expect(Self.layout(cover, (CGSize(width: 20, height: 30), 3)).hairline == 1.0 / 3)
        #expect(Self.layout(cover, (GeneratedCover.nowPlayingPixelSize, 1)).hairline == 3)
    }

    /// The sizes tried: largest first, each 6% smaller, ending at the smallest.
    @Test func theSizesStepDown() {
        let sizes = GeneratedCoverLayout.sizes(from: 76, to: 33)
        #expect(sizes.first == 76)
        #expect(sizes.last == 33)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 > $1 })
        #expect(sizes.count == 15)
        #expect(GeneratedCoverLayout.sizes(from: 10, to: 10) == [10])
    }

    // MARK: - Pictures

    /// Now Playing's picture: 600 x 900, opaque, the book's color at its edge, the same
    /// bytes every time.
    @Test func thePictureIsTheBooksColor() throws {
        let cover = GeneratedCover(title: "Aesop's Fables", author: "Aesop")
        let image = try #require(cover.image(pixelSize: GeneratedCover.nowPlayingPixelSize))
        #expect(image.width == 600 && image.height == 900)
        #expect(image.alphaInfo == .noneSkipLast)
        let pixel = try #require(Self.pixel(of: image, x: 10, y: 10))
        let color = cover.color
        #expect(abs(Int(pixel.red) - Int((color.red * 255).rounded())) <= 1)
        #expect(abs(Int(pixel.green) - Int((color.green * 255).rounded())) <= 1)
        #expect(abs(Int(pixel.blue) - Int((color.blue * 255).rounded())) <= 1)
        #expect(cover.pngData(pixelSize: CoverThumbnail.pixelSize) == cover.pngData(pixelSize: CoverThumbnail.pixelSize))
    }

    /// Siri and the Shortcuts app get a 120 x 180 PNG.
    @Test func theIntentsGetASmallPNG() throws {
        let data = try #require(CoverThumbnail.data(of: GeneratedCover(title: "故乡", author: "鲁迅")))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.png")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 120 && image.height == 180)
    }

    /// The app keeps a layout by everything it depends on.
    @Test func theLayoutsKeyHasEverythingItDependsOn() {
        let book = GeneratedCover(title: "故乡", author: "鲁迅")
        let size = CGSize(width: 48, height: 68)
        let key = GeneratedCoverLayouts.key(of: book, size: size, pixelScale: 3, cornerRadius: 2.88)
        #expect(key == GeneratedCoverLayouts.key(of: book, size: size, pixelScale: 3, cornerRadius: 2.88))
        let others = [
            GeneratedCoverLayouts.key(of: GeneratedCover(title: "故乡", author: nil), size: size, pixelScale: 3, cornerRadius: 2.88),
            GeneratedCoverLayouts.key(of: GeneratedCover(title: "故乡鲁迅", author: nil), size: size, pixelScale: 3, cornerRadius: 2.88),
            GeneratedCoverLayouts.key(of: book, size: CGSize(width: 48, height: 72), pixelScale: 3, cornerRadius: 2.88),
            GeneratedCoverLayouts.key(of: book, size: size, pixelScale: 2, cornerRadius: 2.88),
            GeneratedCoverLayouts.key(of: book, size: size, pixelScale: 3, cornerRadius: 0),
        ]
        #expect(Set(others + [key]).count == others.count + 1)
    }

    /// Where the system's words start and end in `text`, in UTF-16 offsets.
    private static func wordBoundaries(of text: String) -> Set<Int> {
        let string = text as NSString
        let tokenizer = CFStringTokenizerCreate(
            nil, string, CFRange(location: 0, length: string.length), kCFStringTokenizerUnitWordBoundary, nil)
        var boundaries: Set<Int> = []
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            boundaries.formUnion([token.location, token.location + token.length])
        }
        return boundaries
    }

    private static func pixel(of image: CGImage, x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8)? {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (bytes[0], bytes[1], bytes[2])
    }
}
