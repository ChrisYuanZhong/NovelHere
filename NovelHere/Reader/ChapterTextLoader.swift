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

/// The chapter reads under way, and which of them wait for the book's text replacements
/// (decision 121): a rule has no time limit, so a read may last, and the reader says why
/// once one has waited `ChapterTextLoader.replacementNoticeDelay`.
///
/// A change of the book's text ends every read under way; the chapters wanted are read
/// again under the new rules, and each of those reads is asked about only after the delay.
/// When a read waited at the change, the wait is held over that gap (`isHeld`): a rule
/// change that leaves the chapter slow must not take the words away, and with them the bars
/// of a book that cannot open, which are the way to the rule.
nonisolated struct ReplacementWaits: Equatable, Sendable {
    /// The chapter of each read not finished yet, by the number the read was given.
    private var chapters: [Int: Int] = [:]
    /// The reads the library has not been asked about yet.
    private var unanswered: Set<Int> = []
    /// The reads found waiting for replacements.
    private(set) var waiting: Set<Int> = []
    private var count = 0
    /// The hold after a change of the text, by its number; nil when none.
    private var hold: Int?
    private var holdCount = 0
    /// `ChapterTextLoader.replacementNoticeDelay` has passed since the hold began.
    private var holdDelayPassed = false
    /// A read began since the hold did.
    private var readSinceHold = false

    /// A wait is held over a change of the text, until the reads made since are known.
    var isHeld: Bool { hold != nil }

    /// Some read waits for replacements, or a wait is held.
    var isWaiting: Bool { !waiting.isEmpty || isHeld }

    /// A read of `chapter` began; its number.
    mutating func began(chapter: Int) -> Int {
        count += 1
        chapters[count] = chapter
        unanswered.insert(count)
        if isHeld { readSinceHold = true }
        return count
    }

    /// The chapter of a read still under way; nil once it ended or the text changed.
    func chapter(of read: Int) -> Int? {
        chapters[read]
    }

    /// The library said whether the read's chapter is being replaced. Not counted for a
    /// read that ended meanwhile, or one of a text the book no longer shows.
    mutating func answered(_ read: Int, isWaiting: Bool) {
        unanswered.remove(read)
        if isWaiting, chapters[read] != nil { waiting.insert(read) }
        settleHold()
    }

    mutating func ended(_ read: Int) {
        chapters[read] = nil
        unanswered.remove(read)
        waiting.remove(read)
        settleHold()
    }

    /// The book's text changed: the reads under way are of rules that no longer hold, and
    /// nobody waits for them. The chapters wanted are asked for again, and counted anew.
    /// When a read waited (or a wait was held), the wait is held: the hold's number, which
    /// the caller hands to `holdDelayPassed(_:)` after the delay; nil when nothing waited.
    mutating func textChanged() -> Int? {
        let wasWaiting = isWaiting
        chapters = [:]
        unanswered = []
        waiting = []
        hold = nil
        guard wasWaiting else { return nil }
        holdCount += 1
        hold = holdCount
        holdDelayPassed = false
        readSinceHold = false
        return holdCount
    }

    /// The delay has passed since hold `number` began: it ends once every read made since
    /// is answered. Nothing for a hold that a later change replaced.
    mutating func holdDelayPassed(_ number: Int) {
        guard hold == number else { return }
        holdDelayPassed = true
        settleHold()
    }

    /// The hold ends when the reads made since the change are known to wait or not (the
    /// delay passed and each was answered), or all of them ended: then nothing waits.
    private mutating func settleHold() {
        guard isHeld else { return }
        if (holdDelayPassed && unanswered.isEmpty) || (readSinceHold && chapters.isEmpty) { hold = nil }
    }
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
/// A read that has waited a second for the book's replacements is told to the reader
/// (`replacementWaitChanged`), which says so on the page: rules have no time limit, and a
/// slow one is waited for (decision 121). A read goes on only while somebody waits for it
/// (`Awaiters`): one whose askers were all canceled (the reader jumped away, the chapters
/// near the place are others now, the reader closed) is canceled, so the library stops
/// matching for it, and the reader no longer says that it waits.
///
/// Pictures: a chapter is set with their sizes only, read from the files' headers; a page
/// asks for the bitmaps it draws (`picture`), decoded at the size it draws them
/// (`decodedPixels`) and kept up to `keptPictureBytes` (a few pages' worth), least recently
/// used first out. So the memory pictures take is bounded however many a chapter has (an illustrated chapter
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

    /// A build's outcome; nil when a build for another style of the chapter replaced it,
    /// or nobody waited for it any more.
    private typealias Build = Task<Result<ReaderChapter, BookTextError>?, Never>

    /// A chapter being read, or read: its number in `waits`, and the read.
    private nonisolated struct ContentRead: Sendable {
        let number: Int
        let task: Task<Result<ShownChapter, BookTextError>, Never>
    }

    /// What askers wait for (`awaiters`).
    private nonisolated enum Work: Hashable, Sendable {
        case read(Int)
        case build(Build)
    }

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
    /// Decoded pictures are kept for this many pages, each filled by one: the page shown and
    /// two on either side.
    nonisolated static let keptPicturePages = 5
    /// How long a chapter waits for the book's replacements before the reader says so:
    /// under it, the words would only blink.
    static let replacementNoticeDelay = Duration.seconds(1)

    /// Some chapter on its way to the screen has waited `replacementNoticeDelay` for the
    /// book's replacements, and still does (or did until the book's text changed a moment
    /// ago, `ReplacementWaits.isHeld`).
    var isApplyingReplacements: Bool {
        waits.isHeld || waits.waiting.contains { awaiters.isNoticed(.read($0)) }
    }
    /// Called when `isApplyingReplacements` changes.
    var replacementWaitChanged: ((Bool) -> Void)?
    /// `isApplyingReplacements` as last told.
    private var toldApplyingReplacements = false

    private var waits = ReplacementWaits() {
        didSet { tellReplacementWait() }
    }
    /// Who waits for each read and build not finished.
    private var awaiters = Awaiters<Work>() {
        didSet { tellReplacementWait() }
    }
    private let bookID: String
    private let library: BookLibrary
    private var texts: [TextKey: Build] = [:]
    /// Keys of `texts`, least recently used first; the same for the others.
    private var textOrder: [TextKey] = []
    /// The builds not finished yet.
    private var building: Set<TextKey> = []
    private var contents: [Int: ContentRead] = [:]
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
    /// The most bytes of decoded pictures kept, from the page they are shown on (`setPage`);
    /// before any page is laid out, only the last one is.
    private var keptPictureBytes = 0

    init(bookID: String, library: BookLibrary) {
        self.bookID = bookID
        self.library = library
    }

    /// The chapter in `style`, from the ones kept or read and set now; nil when the chapter
    /// was asked for in another style before this build finished (the asker's style is no
    /// longer the reader's), or when the book's text changed meanwhile (`textChanged`: the
    /// asker's layout is no longer the reader's either, the model lays the surface out anew),
    /// or when the asker's own task was canceled (it no longer wants the chapter; when it
    /// was the last to wait, the build and its read are given up).
    /// A failure is not kept: asking again reads the chapter again.
    func chapter(_ index: Int, style: ReaderTextStyle) async throws(BookTextError) -> ReaderChapter? {
        let key = TextKey(chapter: index, style: style)
        let version = textVersion
        let task = texts[key] ?? makeText(key)
        Self.touch(key, in: &textOrder)
        let result = await value(of: task, as: .build(task)) { [weak self] in self?.abandonBuild(task, key: key) }
        // Asked for before the book's text changed: whatever came is of the text of before.
        guard version == textVersion, !Task.isCancelled else { return nil }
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
        let chapter = try await shown(index, quietly: false)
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
    ///
    /// `quietly`: for a mark only, nothing on its way to the screen: the wait is not told
    /// to the reader (`Awaiters`).
    func sentence(
        chapter index: Int, containingStored offset: Int, quietly: Bool = false
    ) async throws(BookTextError) -> ChapterSentence? {
        let chapter = try await shown(index, quietly: quietly)
        return await Self.sentence(in: chapter.content.text, offsets: chapter.offsets, containingStored: offset)
    }

    /// The map between the chapter's text as the book shows it now and its stored text
    /// (decision 121): what a stored place coming in (a saved position, a bookmark, a
    /// contents entry) is converted with before the chapter is on screen. A failure is not
    /// kept. `quietly`: as for `sentence(chapter:containingStored:quietly:)`.
    func offsets(chapter index: Int, quietly: Bool = false) async throws(BookTextError) -> OffsetMap {
        try await shown(index, quietly: quietly).offsets
    }

    /// The chapter as the book shows it now. A read the book's text changed under is not
    /// this text's: the chapter is read again (each `textChanged` ends what was being read,
    /// so this ends with the last change). An asker whose own task is canceled gets
    /// `.replacementsUnfinished` if the chapter still waited for the book's replacements.
    private func shown(_ index: Int, quietly: Bool) async throws(BookTextError) -> ShownChapter {
        while true {
            let version = textVersion
            let read = contentRead(index)
            let result = await value(of: read.task, as: .read(read.number), quietly: quietly) { [weak self] in
                self?.abandonRead(read.number, task: read.task, chapter: index)
            }
            guard version == textVersion else { continue }
            switch result {
            case .success(let chapter):
                return chapter
            case .failure(let error):
                if contents[index]?.number == read.number { forgetContent(index) }
                throw error
            }
        }
    }

    /// `task`'s value for an asker who waits for it as `work`: the asker is listed while it
    /// waits, and `abandon` is called when its task is canceled and nobody else waits.
    private func value<Value: Sendable>(
        of task: Task<Value, Never>, as work: Work, quietly: Bool = false, abandon: @escaping @MainActor @Sendable () -> Void
    ) async -> Value {
        let token = awaiters.join(work, quietly: quietly)
        let value = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.awaiters.leave(work, token: token) == true { abandon() }
            }
        }
        _ = awaiters.leave(work, token: token)
        return value
    }

    /// Nobody waits any more for a read that is not finished: it is canceled, which lets
    /// the library stop the matching for it, and forgotten.
    private func abandonRead(_ number: Int, task: Task<Result<ShownChapter, BookTextError>, Never>, chapter index: Int) {
        guard waits.chapter(of: number) != nil else { return }
        task.cancel()
        if contents[index]?.number == number { forgetContent(index) }
    }

    /// Nobody waits any more for a build that is not finished: canceled and forgotten, and
    /// with it its wait for the chapter's read.
    private func abandonBuild(_ task: Build, key: TextKey) {
        guard texts[key] == task, building.contains(key) else { return }
        task.cancel()
        forget(key)
    }

    private func tellReplacementWait() {
        let isApplying = isApplyingReplacements
        guard isApplying != toldApplyingReplacements else { return }
        toldApplyingReplacements = isApplying
        replacementWaitChanged?(isApplying)
    }

    /// The book's shown text changed (`BookTextChange.textChanged`, decision 121): every
    /// chapter read and set goes, and those still being read or set are canceled and not
    /// handed out (`textVersion`): whoever still wants one asks again (`shown` does by
    /// itself), which is a read of the new text, counted and watched anew. A read left
    /// waiting would be made again inside the library under the new rules, unseen: if those
    /// are slow too, nothing would say so. The pictures stay: no replacement touches them.
    func textChanged() {
        textVersion += 1
        for task in texts.values { task.cancel() }
        for read in contents.values { read.task.cancel() }
        texts = [:]
        textOrder = []
        building = []
        contents = [:]
        contentOrder = []
        guard let hold = waits.textChanged() else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.replacementNoticeDelay)
            self?.waits.holdDelayPassed(hold)
        }
    }

    /// The reader closed: everything still being read or set is canceled, so that nothing
    /// of this book is matched for a reader that is gone (decision 121: the library's
    /// replacement slots are shared by every book).
    func stop() {
        for task in texts.values { task.cancel() }
        for read in contents.values { read.task.cancel() }
    }

    private func makeText(_ key: TextKey) -> Build {
        for other in building where other.chapter == key.chapter && other != key {
            texts[other]?.cancel()
            forget(other)
        }
        let read = contentRead(key.chapter)
        let version = textVersion
        let task = Build { [weak self] () -> Result<ReaderChapter, BookTextError>? in
            guard let self else { return nil }
            let result = await value(of: read.task, as: .read(read.number)) { [weak self] in
                self?.abandonRead(read.number, task: read.task, chapter: key.chapter)
            }
            // Canceled: no asker is left, or the book's text changed. Its read may have
            // been given up with it, which is no failure of the chapter.
            guard !Task.isCancelled else { return nil }
            let shown: ShownChapter
            switch result {
            case .success(let value): shown = value
            case .failure(let error): return .failure(error)
            }
            let content = shown.content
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

    private func contentRead(_ index: Int) -> ContentRead {
        if let kept = contents[index] {
            Self.touch(index, in: &contentOrder)
            return kept
        }
        let library = library
        let bookID = bookID
        let number = waits.began(chapter: index)
        let task = Task { [weak self] () -> Result<ShownChapter, BookTextError> in
            defer { self?.waits.ended(number) }
            do throws(BookTextError) {
                return .success(try await library.shownChapter(bookID: bookID, index: index))
            } catch {
                return .failure(error)
            }
        }
        // Asked once, after the delay: the library replaces a chapter from the moment it is
        // asked for, so a read that waits for replacements at all does by then.
        Task { [weak self] in
            try? await Task.sleep(for: Self.replacementNoticeDelay)
            guard self?.waits.chapter(of: number) != nil else { return }
            let isWaiting = await library.isApplyingReplacements(bookID: bookID, index: index)
            self?.waits.answered(number, isWaiting: isWaiting)
        }
        let read = ContentRead(number: number, task: task)
        contents[index] = read
        Self.touch(index, in: &contentOrder)
        // A read pushed out while somebody still waits for it goes on for them, and is
        // given up when they leave (`abandonRead`).
        while contentOrder.count > Self.keptContents { contents[contentOrder.removeFirst()] = nil }
        return read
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

    /// The page the reader's text is set on now, which says how much a picture takes at most.
    func setPage(_ spec: PageSpec, scale: CGFloat) {
        keptPictureBytes = Self.pictureBytes(on: spec, scale: scale)
    }

    /// The bytes of the pictures kept for pages of `spec` at `scale`: `keptPicturePages`
    /// pictures as wide as the text and as tall as the page, 4 bytes a pixel.
    nonisolated static func pictureBytes(on spec: PageSpec, scale: CGFloat) -> Int {
        let width = (spec.textRect.width * scale).rounded(.up)
        let height = (spec.size.height * scale).rounded(.up)
        return Int(width) * Int(height) * 4 * keptPicturePages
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
        while pictureBytes.values.reduce(0, +) > keptPictureBytes,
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
