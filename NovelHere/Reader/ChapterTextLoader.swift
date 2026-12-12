import BookLibrary
import CoreGraphics
import CoreModel
import ListeningShared
import ReaderLayout

/// A chapter set for the reader: its title and its text in the reader's type. The text is the
/// SHOWN text (the book's text replacements applied, decision 121); `map` leads from its
/// offsets to the STORED text's, which is what the reader saves and hands on, and back. The
/// chapter on screen carries its own map, so a place on it is always converted with the map
/// of the very text it was read from, whatever the book's text is by now.
nonisolated struct ReaderChapter: Sendable {
    let index: Int
    let title: String
    let text: ChapterText
    /// Between this text's offsets and the stored text's.
    let map: OffsetMap
    /// The loader's `textVersion` the chapter was read under: one read before the book's
    /// text last changed is older than the loader's.
    let textVersion: Int

    /// - Parameter map: nil for a chapter shown as stored (nothing replaced).
    init(index: Int, title: String, text: ChapterText, map: OffsetMap? = nil, textVersion: Int = 0) {
        self.index = index
        self.title = title
        self.text = text
        self.map = map ?? .identity(length: text.text.utf16.count)
        self.textVersion = textVersion
    }

    /// Whether `other`, the same chapter read again, is set exactly as this one: the same
    /// characters in the same type (`ChapterText.laysOutLike`), so every line and page of
    /// this one is a line and page of `other`. After a change of the book's text (decision
    /// 121) most chapters are: a text replacement that matches nothing in a chapter leaves
    /// its text as it was. Such a chapter keeps its lines on screen, untouched; one that is
    /// not is laid out anew around the reader's place.
    func isSetLike(_ other: ReaderChapter) -> Bool {
        index == other.index && text.laysOutLike(other.text)
    }

    /// This chapter as the book's text is now, given `current`, the same chapter read again
    /// and set like this one (`isSetLike`; any other is returned as it came): the text
    /// stays the very one a surface has drawn, so nothing is drawn again, and the map and
    /// the version are the new read's (decision 121).
    func renewed(by current: ReaderChapter) -> ReaderChapter {
        guard isSetLike(current) else { return current }
        return ReaderChapter(index: index, title: current.title, text: text, map: current.map, textVersion: current.textVersion)
    }
}

/// The listening side's sentence that holds a stored place, in a chapter as the reader shows
/// it (`ChapterTextLoader.sentence`): where it is in the shown text, and in the stored text.
nonisolated struct ChapterSentence: Equatable, Sendable {
    var shown: Range<Int>
    var stored: Range<Int>
}

/// Reads a book's chapters and sets them in the reader's type (`ReaderLayout.ChapterText`,
/// PLAN 4.5) off the main actor, for the pages: a chapter can be over 100,000 characters.
/// It also decodes the book's pictures for the pages that show them.
///
/// Keeps the last few chapters set, so turning back into the previous chapter, or changing
/// the page turn, does not set it again; a change of style reuses the chapter read and only
/// sets the text anew. Requests for the same chapter in the same
/// style share one build, and a build for a style the chapter has since been asked for in
/// another (a color dragged across the picker) is dropped before it sets the text.
///
/// The chapters are read as the library shows them (`BookLibrary.shownChapter`, decision 121:
/// the book's text replacements applied), each with its map to the stored text. When the
/// book's shown text changes (`textChanged`), everything read and set goes and `textVersion`
/// rises: a chapter still being set from the text of before is not handed out, and the
/// reader lays its surface out anew (`ReaderModel.bookTextChanged`), which asks again.
///
/// Pictures: a chapter is set with their sizes only, read from the files' headers; a page
/// asks for the bitmaps it draws (`picture`), decoded at the size it draws them
/// (`decodedPixels`) and kept up to `keptPictureBytes`, least recently used first out. So
/// the memory pictures take is bounded however many a chapter has (an illustrated chapter
/// of 40 pictures would take 345 MB decoded at once). One per reader.
final class ChapterTextLoader {
    private struct TextKey: Hashable {
        let chapter: Int
        let style: ReaderTextStyle
    }

    private struct ImageKey: Hashable {
        let name: String
        let maxPixels: CGFloat
    }

    /// A build's outcome; nil when a build for another style of the chapter replaced it.
    private typealias Build = Task<Result<ReaderChapter, BookTextError>?, Never>

    /// A picture's size as read from its header: nil for one the book does not have, or
    /// that is not a picture (it takes no room). Not `isFinal` when the book could not be
    /// read: that failure may pass, and the next chapter set with the picture reads it again.
    private struct SizeRead: Sendable {
        let size: CGSize?
        let isFinal: Bool
    }

    /// A picture decoded: nil for one the book does not have, or that is not a picture.
    /// Not `isFinal` when the book could not be read: that failure may pass, and the next
    /// page that asks reads it again (as `SizeRead`).
    private struct PictureRead: Sendable {
        let image: CGImage?
        let isFinal: Bool
    }

    /// The chapters a scrolling window holds and one beyond either end
    /// (`ScrollWindow.maximumBlocks`), so a change of colors, which sets every chapter of
    /// the window again, finds the chapters it read and the texts the change before set; the
    /// pages need three.
    static let keptTexts = ScrollWindow.maximumBlocks + 2
    static let keptContents = ScrollWindow.maximumBlocks + 2
    /// Decoded pictures kept: at least five filling the column (a full-page picture is up to
    /// 9.6 MB on an iPhone 17 at 3x).
    static let keptPictureBytes = 64 << 20

    private let bookID: String
    private let library: BookLibrary
    private var texts: [TextKey: Build] = [:]
    /// Keys of `texts`, least recently used first; the same for the others.
    private var textOrder: [TextKey] = []
    /// The builds not finished yet.
    private var building: Set<TextKey> = []
    private var contents: [Int: Task<Result<ShownChapter, BookTextError>, Never>] = [:]
    private var contentOrder: [Int] = []
    /// Counts the changes of the book's shown text (`textChanged`): what was read under an
    /// older count is of a text the book no longer shows.
    private(set) var textVersion = 0
    /// Pictures' sizes, kept for the reader's life: a few bytes each.
    private var sizes: [ImageKey: Task<SizeRead, Never>] = [:]
    private var pictures: [ImageKey: Task<PictureRead, Never>] = [:]
    private var pictureOrder: [ImageKey] = []
    /// The bytes of each decoded picture kept.
    private var pictureBytes: [ImageKey: Int] = [:]

    init(bookID: String, library: BookLibrary) {
        self.bookID = bookID
        self.library = library
    }

    /// The chapter in `style`, from the ones kept or read and set now; nil when the chapter
    /// was asked for in another style before this build finished (the asker's style is no
    /// longer the reader's), or when the book's text changed meanwhile (`textChanged`: the
    /// asker's layout is no longer the reader's either, the model lays the surface out anew).
    /// A failure is not kept: asking again reads the chapter again.
    func chapter(_ index: Int, style: ReaderTextStyle) async throws(BookTextError) -> ReaderChapter? {
        let key = TextKey(chapter: index, style: style)
        let version = textVersion
        let task = texts[key] ?? makeText(key)
        Self.touch(key, in: &textOrder)
        let result = await task.value
        // Asked for before the book's text changed: whatever came is of the text of before.
        guard version == textVersion else { return nil }
        switch result {
        case .success(let chapter):
            return chapter
        case .failure(let error):
            if texts[key] == task { forget(key) }
            forgetContent(index)
            throw error
        case nil:
            if texts[key] == task { forget(key) }
            return nil
        }
    }

    /// The listening side's sentence that holds `offset` in the chapter (`SentenceSplitter`
    /// over its display text, as `ChapterText.sentenceRange` finds it), from the chapter as
    /// read, whatever the style: a change of style meanwhile does not lose it. Nil for a
    /// chapter without sentences. A failure is not kept, as for `chapter`.
    func sentenceRange(chapter index: Int, containing offset: Int) async throws(BookTextError) -> Range<Int>? {
        let chapter = try await shown(index)
        return await Self.sentenceRange(in: chapter.content.text, containing: offset)
    }

    /// The listening side's sentence that holds the STORED place `offset` of the chapter (a
    /// listening position as stored, decision 121): its range in the text shown now, and in
    /// the stored text. Nil for a chapter without sentences. A failure is not kept.
    ///
    /// By the listening side's one rule for a stored place
    /// (`PreparedChapter.sentenceIndex(containingStored:)`), so the sentence is the one the
    /// coordinator plays, marks and hands back for that place (decision 118: the sentence
    /// Stop names comes back to the reader's Play as its stored start). Where a replacement
    /// holds a sentence end, that start is the replacement's, which the shown text has in
    /// the sentence before: the place's shown offset alone would find that one.
    func sentence(chapter index: Int, containingStored offset: Int) async throws(BookTextError) -> ChapterSentence? {
        let chapter = try await shown(index)
        return await Self.sentence(in: chapter.content.text, offsets: chapter.offsets, containingStored: offset)
    }

    /// The map between the chapter's text as the book shows it now and its stored text
    /// (decision 121): what a stored place coming in (a saved position, a bookmark, a
    /// contents entry) is converted with before the chapter is on screen. A failure is not
    /// kept.
    func offsets(chapter index: Int) async throws(BookTextError) -> OffsetMap {
        try await shown(index).offsets
    }

    /// The chapter as the book shows it now. A read the book's text changed under is not
    /// this text's: the chapter is read again (each `textChanged` drops what was read, so
    /// this ends with the last change).
    private func shown(_ index: Int) async throws(BookTextError) -> ShownChapter {
        while true {
            let version = textVersion
            let read = contentRead(index)
            let result = await read.value
            guard version == textVersion else { continue }
            switch result {
            case .success(let chapter):
                return chapter
            case .failure(let error):
                if contents[index] == read { forgetContent(index) }
                throw error
            }
        }
    }

    /// The book's shown text changed (`BookTextChange.textChanged`, decision 121): every
    /// chapter read and set goes, and those still being set are not handed out
    /// (`textVersion`). The pictures stay: no replacement touches them.
    func textChanged() {
        textVersion += 1
        for task in texts.values { task.cancel() }
        texts = [:]
        textOrder = []
        building = []
        contents = [:]
        contentOrder = []
    }

    private func makeText(_ key: TextKey) -> Build {
        for other in building where other.chapter == key.chapter && other != key {
            texts[other]?.cancel()
            forget(other)
        }
        let read = contentRead(key.chapter)
        let version = textVersion
        let task = Build { [weak self] () -> Result<ReaderChapter, BookTextError>? in
            let shown: ShownChapter
            switch await read.value {
            case .success(let value): shown = value
            case .failure(let error): return .failure(error)
            }
            let content = shown.content
            guard let self else { return nil }
            // Every picture's header is read before the first is awaited.
            let reading = Set(content.attachments.map(\.resourceName)).map { name in
                let sizeKey = ImageKey(name: name, maxPixels: key.style.imageMaxPixels)
                return (sizeKey, size(sizeKey))
            }
            var pictureSizes: [String: CGSize] = [:]
            for (sizeKey, task) in reading {
                let read = await task.value
                if let size = read.size { pictureSizes[sizeKey.name] = size }
                if !read.isFinal, sizes[sizeKey] == task { sizes[sizeKey] = nil }
            }
            guard !Task.isCancelled else { return nil }
            let chapter = await Self.set(
                shown, pictureSizes: pictureSizes, chapter: key.chapter, style: key.style, textVersion: version)
            // The book's text changed while this was set: `textChanged` already let it go.
            guard version == textVersion else { return nil }
            building.remove(key)
            return .success(chapter)
        }
        texts[key] = task
        building.insert(key)
        Self.touch(key, in: &textOrder)
        while textOrder.count > Self.keptTexts { forget(textOrder[0]) }
        return task
    }

    private func forget(_ key: TextKey) {
        texts[key] = nil
        building.remove(key)
        textOrder.removeAll { $0 == key }
    }

    private func forgetContent(_ index: Int) {
        contents[index] = nil
        contentOrder.removeAll { $0 == index }
    }

    private func contentRead(_ index: Int) -> Task<Result<ShownChapter, BookTextError>, Never> {
        if let kept = contents[index] {
            Self.touch(index, in: &contentOrder)
            return kept
        }
        let library = library
        let bookID = bookID
        let task = Task { () -> Result<ShownChapter, BookTextError> in
            do throws(BookTextError) {
                return .success(try await library.shownChapter(bookID: bookID, index: index))
            } catch {
                return .failure(error)
            }
        }
        contents[index] = task
        Self.touch(index, in: &contentOrder)
        while contentOrder.count > Self.keptContents { contents[contentOrder.removeFirst()] = nil }
        return task
    }

    // MARK: - Pictures

    /// The longer side, in pixels, to decode a picture at that is drawn `size` points large
    /// at `scale` (`ChapterText.displaySize`, `PagePicture.rect`): no larger than it is
    /// drawn, so a picture costs what it shows (a chapter's illustration drawn across the
    /// column, 362 points on an iPhone 17, is 1,086 pixels wide, not the screen's 2,622),
    /// and never over `limit` (the style's `imageMaxPixels`).
    nonisolated static func decodedPixels(drawing size: CGSize, scale: CGFloat, limit: CGFloat) -> CGFloat {
        min(max((max(size.width, size.height) * scale).rounded(.up), 1), limit)
    }

    /// A picture of the book as a page draws it, decoded at most `maxPixels` on its longer
    /// side; nil for one the book does not have, or that is not a picture.
    func picture(named name: String, maxPixels: CGFloat) async -> CGImage? {
        let key = ImageKey(name: name, maxPixels: maxPixels)
        if let kept = pictures[key] {
            Self.touch(key, in: &pictureOrder)
            return await kept.value.image
        }
        let library = library
        let bookID = bookID
        let task = Task { await Self.decode(name, bookID: bookID, library: library, maxPixels: maxPixels) }
        pictures[key] = task
        Self.touch(key, in: &pictureOrder)
        let read = await task.value
        let image = read.image
        guard pictures[key] == task else { return image }
        guard read.isFinal else {
            pictures[key] = nil
            pictureOrder.removeAll { $0 == key }
            return nil
        }
        pictureBytes[key] = image.map { $0.bytesPerRow * $0.height } ?? 0
        // The oldest decoded pictures go once the kept ones are over the limit; the one
        // just decoded stays, the page asking for it is about to draw it.
        while pictureBytes.values.reduce(0, +) > Self.keptPictureBytes,
            let oldest = pictureOrder.first(where: { $0 != key && pictureBytes[$0] != nil })
        {
            pictures[oldest] = nil
            pictureBytes[oldest] = nil
            pictureOrder.removeAll { $0 == oldest }
        }
        return image
    }

    /// Decodes the pictures a page or a slice draws (by name, at the size each is drawn in
    /// points) at `scale`, none larger than `limit` (`decodedPixels`), one by one in name
    /// order, and hands each to `show` as it comes. The caller keeps the task and cancels it
    /// once the pictures are no longer wanted (another page or slice, or none).
    func loadPictures(
        _ drawn: [(name: String, size: CGSize)], scale: CGFloat, limit: CGFloat, show: @escaping (String, CGImage) -> Void
    ) -> Task<Void, Never> {
        let sizes = Dictionary(
            drawn.map { ($0.name, Self.decodedPixels(drawing: $0.size, scale: scale, limit: limit)) }, uniquingKeysWith: max)
        return Task {
            for (name, maxPixels) in sizes.sorted(by: { $0.key < $1.key }) {
                guard let image = await picture(named: name, maxPixels: maxPixels) else { continue }
                guard !Task.isCancelled else { return }
                show(name, image)
            }
        }
    }

    private func size(_ key: ImageKey) -> Task<SizeRead, Never> {
        if let kept = sizes[key] { return kept }
        let library = library
        let bookID = bookID
        let task = Task { await Self.readSize(key.name, bookID: bookID, library: library, maxPixels: key.maxPixels) }
        sizes[key] = task
        return task
    }

    // MARK: - Memory

    /// Lets go of every chapter set and read and every picture decoded (the app went to
    /// the background, or memory runs short): the pages on screen keep what they show, and
    /// the rest is read again when asked for.
    func releaseMemory() {
        texts = [:]
        textOrder = []
        building = []
        contents = [:]
        contentOrder = []
        pictures = [:]
        pictureOrder = []
        pictureBytes = [:]
    }

    private static func touch<Key: Equatable>(_ key: Key, in order: inout [Key]) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    // MARK: - Off the main actor

    /// A picture of the book decoded for the screen (`PictureRead`).
    @concurrent
    private nonisolated static func decode(
        _ name: String, bookID: String, library: BookLibrary, maxPixels: CGFloat
    ) async -> PictureRead {
        do throws(BookTextError) {
            let data = try await library.resource(bookID: bookID, named: name)
            return PictureRead(image: ChapterText.decodeImage(data, maxPixelSize: maxPixels), isFinal: true)
        } catch {
            return PictureRead(image: nil, isFinal: error == .resourceNotFound)
        }
    }

    /// The size the picture is decoded at, from its header (`SizeRead`).
    @concurrent
    private nonisolated static func readSize(
        _ name: String, bookID: String, library: BookLibrary, maxPixels: CGFloat
    ) async -> SizeRead {
        do throws(BookTextError) {
            let data = try await library.resource(bookID: bookID, named: name)
            return SizeRead(size: ChapterText.imagePixelSize(data, maxPixelSize: maxPixels), isFinal: true)
        } catch {
            return SizeRead(size: nil, isFinal: error == .resourceNotFound)
        }
    }

    @concurrent
    private nonisolated static func sentenceRange(in text: String, containing offset: Int) async -> Range<Int>? {
        let sentences = SentenceSplitter().sentences(in: text)
        return sentences.index(containing: offset).map { sentences[$0].range }
    }

    /// `sentence(chapter:containingStored:)` over a chapter's shown text and its map.
    @concurrent
    nonisolated static func sentence(
        in text: String, offsets: OffsetMap, containingStored offset: Int
    ) async -> ChapterSentence? {
        let shown = SentenceSplitter().sentences(in: text).map(\.range)
        let stored = shown.map { offsets.stored(fromShown: $0) }
        guard let index = PreparedChapter.sentenceIndex(inStoredRanges: stored, containingStored: offset) else { return nil }
        return ChapterSentence(shown: shown[index], stored: stored[index])
    }

    @concurrent
    private nonisolated static func set(
        _ shown: ShownChapter, pictureSizes: [String: CGSize], chapter: Int, style: ReaderTextStyle, textVersion: Int
    ) async -> ReaderChapter {
        let text = text(of: shown.content, pictureSizes: pictureSizes, style: style)
        return ReaderChapter(
            index: chapter, title: shown.content.title, text: text, map: shown.offsets, textVersion: textVersion)
    }

    /// A chapter's text set in `style`: everything of the style that sets text reaches it.
    nonisolated static func text(
        of content: ChapterContent, pictureSizes: [String: CGSize], style: ReaderTextStyle
    ) -> ChapterText {
        ChapterText(
            content: content, appearance: style.appearance, palette: style.palette, language: style.language,
            pictureSizes: pictureSizes, boldText: style.boldText, increasedContrast: style.increasedContrast)
    }
}
