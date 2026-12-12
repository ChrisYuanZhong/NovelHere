import CoreModel
import Foundation
@testable import ReaderLayout

/// Chapters of NovelHere's own sample sentences (written for these tests) with the book's
/// colors in them, for the tests of text drawn under a mark (`PageFrame.redrawBookColors`).
struct MarkedChapter {
    static let sentences = [
        "清晨的雾气慢慢散开，河边的小路上传来自行车的铃声。",
        "她把旧地图摊在桌上，用铅笔圈出明天要走的路线。",
        "雨停以后，屋檐还在滴水，窗台上的花盆积了一层薄薄的水。",
        "图书馆的灯一盏一盏亮起来，书架之间只剩下翻页的声音。",
        "他数了数口袋里的硬币，决定先去车站旁边的小店买一杯热茶。",
        "山坡上的风很大，晾在绳子上的床单像帆一样鼓起来。",
        "老师在黑板上画了一条长长的河，又在河边添了三棵树。",
        "夜里的火车经过小镇，汽笛声在空旷的田野上回荡了很久。",
    ]

    static let royalBlue = ReaderColor(hex: 0x4169E1)

    var chapter = FormattedChapter()
    /// The colored phrases, in text order.
    var colored: [Range<Int>] = []
    /// A sentence of the theme's text in each paragraph, in text order.
    var plain: [Range<Int>] = []

    /// `count` paragraphs of three sentences, the middle one in a color of the book (royal
    /// blue, a dark red, teal in turn), every third one underlined as a link is.
    static func paragraphs(_ count: Int) -> MarkedChapter {
        let colors = [royalBlue, ReaderColor(hex: 0xB50A02), ReaderColor(hex: 0x008080)]
        var marked = MarkedChapter()
        for index in 0..<count {
            let first = sentences[index % sentences.count]
            let middle = sentences[(index + 3) % sentences.count]
            let last = sentences[(index + 5) % sentences.count]
            var kinds: [ChapterContent.StyleRun.Kind] = [.color(colors[index % colors.count])]
            if index % 3 == 2 { kinds.append(.underline) }
            marked.chapter.paragraph(first, marked: middle, name: "colored\(index)", kinds, after: last)
            let colored = marked.chapter.range("colored\(index)")
            marked.colored.append(colored)
            let start = colored.lowerBound - first.utf16.count
            marked.plain.append(start..<colored.lowerBound)
        }
        return marked
    }

    /// Enough paragraphs for more than 40 phone pages.
    static let long = paragraphs(300)

    var content: ChapterContent { chapter.content }
}
