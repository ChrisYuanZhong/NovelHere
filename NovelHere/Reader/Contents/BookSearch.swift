import CoreModel
import BookLibrary
import Foundation
import Listening
import Observation

/// One in-book search at a time (PLAN 2 Reader "in-book search"), for the contents sheet:
/// the query as typed, the hits as they stream in from the facade grouped by chapter, how
/// many there are and how the search ended.
///
/// Typing starts a new search once the keys rest for `typingPause`, on the field's committed
/// text only (`onCommittedTextChange`): while an input method composes (Pinyin's "rizi"
/// before 日子 is chosen) nothing is searched. A new query cancels the search under way,
/// which stops the library before its next chapter, and its late hits are dropped.
/// Submitting searches at once. Results stay until the new search's first hits take their
/// place, or it ends with none, so the list does not blink empty at every pause in typing.
///
/// Hits are shown in batches, every `batchInterval`, at most `batchSize` at a time: one by
/// one, a common word's thousand hits redrew the list a thousand times and took seconds to
/// arrive (seen in the simulator); all at once, a thousand rows held the main thread for
/// 100 ms in one update (measured), a stall while the keyboard or the sheet moves. The
/// search's ending is shown once its last hits are.
///
/// The hits are offsets of the book's shown text (decision 121). When the reader shows
/// another text (`readerTextChanged`), they are stale (`isStale`): the search is run again
/// when the sheet shows it (`searchAgainIfStale`), not for every change made while another
/// segment is up.
@Observable
final class BookSearch {
    enum Status: Equatable {
        /// No query.
        case idle
        case searching
        case finished
        /// The library stopped at its hit limit (`BookLibrary.searchHitLimit`): there may be more.
        case capped(limit: Int)
        /// Worded for the screen.
        case failed(String)

        /// Submitting the query searched again leaves the search as it is: under way, or
        /// over with its hits. With no query, or after a failure, Search searches.
        var keepsOnSubmit: Bool {
            switch self {
            case .searching, .finished, .capped: true
            case .idle, .failed: false
            }
        }
    }

    /// One chapter's hits, in the order of the text.
    struct ChapterHits: Identifiable {
        let chapterIndex: Int
        let title: String
        var hits: [SearchHit]
        var id: TextPosition { hits[0].position }
    }

    /// The search field's text.
    var query = ""
    /// The query the results are for.
    private(set) var searchedQuery = ""
    private(set) var chapters: [ChapterHits] = []
    private(set) var hitCount = 0
    private(set) var status = Status.idle
    /// The hit limit the results shown stopped at (`Status.capped`), also while they stay
    /// under the next search: the notice above them goes when they do, and the list does not
    /// jump under it.
    private(set) var resultsLimit: Int?
    /// How many searches have shown their first hits: the list then starts at its top.
    private(set) var resultsShown = 0
    /// How many searches have ended, for VoiceOver: one that ends as the one before it did,
    /// at once, may change nothing else that is seen.
    private(set) var searchesEnded = 0

    /// The reader's `textVersion`, as the sheet last gave it.
    @ObservationIgnored private var readerVersion = 0
    /// The version the hits held are of (`TextVersionMark`).
    @ObservationIgnored private var results = TextVersionMark()
    @ObservationIgnored private var running: Task<Void, Never>?
    /// Hits received and not shown yet.
    @ObservationIgnored private var pending: [SearchHit] = []
    /// The results shown are an earlier search's: the next hits replace them.
    @ObservationIgnored private var holdsEarlierResults = false

    /// How long the keys rest before a typed query is searched.
    static let typingPause = Duration.milliseconds(300)
    /// How often hits that came in are added to the list.
    static let batchInterval = Duration.milliseconds(100)
    /// The most hits added at a time.
    static let batchSize = 100

    /// The field's committed text changed to `query` (`now` false), or the field was
    /// submitted (`now` true).
    func queryChanged(_ query: String, bookID: String, services: NovelHereServices, now: Bool) {
        guard !query.allSatisfy(\.isWhitespace) else {
            stop()
            clearResults()
            pending = []
            searchedQuery = ""
            status = .idle
            results.cleared()
            return
        }
        // Submitting what is already searched (or being searched) does not start again; a
        // search that failed does.
        if now, query == searchedQuery, status.keepsOnSubmit { return }
        stop()
        running = Task { [weak self] in
            if !now {
                do {
                    try await Task.sleep(for: Self.typingPause)
                } catch {
                    return
                }
            }
            await self?.run(query, hits: services.search(bookID: bookID, query: query))
        }
    }

    /// Stops the search under way (a new query, or the sheet closing).
    func stop() {
        running?.cancel()
        running = nil
    }

    /// The hits held are of a text the reader no longer shows.
    var isStale: Bool { results.isStale }

    /// The reader's shown text is at `version` (`ReaderNavigating.textVersion`): hits found
    /// under another are stale from now on.
    func readerTextChanged(to version: Int) {
        readerVersion = version
        results.textChanged(to: version)
    }

    /// The search is on screen: stale hits are found again in the text shown now, at once.
    func searchAgainIfStale(bookID: String, services: NovelHereServices) {
        guard results.isStale, !searchedQuery.isEmpty else { return }
        let query = searchedQuery
        stop()
        running = Task { [weak self] in
            await self?.run(query, hits: services.search(bookID: bookID, query: query))
        }
    }

    private func clearResults() {
        chapters = []
        hitCount = 0
        resultsLimit = nil
        holdsEarlierResults = false
    }

    /// One search, from its hits as they come to its end. Not private for the tests.
    func run(_ query: String, hits: AsyncThrowingStream<SearchHit, Error>) async {
        guard !Task.isCancelled else { return }
        // Stale hits are places of a text the reader no longer shows: they go at once.
        if results.isStale { clearResults() }
        holdsEarlierResults = hitCount > 0
        results.made(under: readerVersion)
        searchedQuery = query
        pending = []
        status = .searching
        let batches = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.batchInterval)
                self?.showPending()
            }
        }
        defer { batches.cancel() }
        let ending: Status
        do {
            for try await hit in hits {
                guard !Task.isCancelled else { return }
                pending.append(hit)
            }
            ending = .finished
        } catch {
            switch error as? BookSearchError {
            case .hitLimitReached(let limit):
                ending = .capped(limit: limit)
            case .text(let error):
                ending = .failed(error.message)
            case nil:
                ending = .failed(String(localized: "The book couldn't be searched."))
            }
        }
        // The hits still waiting are shown batch by batch before the search's end.
        while !pending.isEmpty {
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: Self.batchInterval)
        }
        guard !Task.isCancelled else { return }
        // It found nothing: the earlier results go with its end.
        if holdsEarlierResults { clearResults() }
        status = ending
        if case .capped(let limit) = ending { resultsLimit = limit }
        searchesEnded += 1
    }

    /// Adds up to `batchSize` of the hits that came in to their chapters; a search's first
    /// ones take the place of the earlier results, in one step.
    private func showPending() {
        guard !pending.isEmpty else { return }
        let batch = pending.prefix(Self.batchSize)
        let isFirst = holdsEarlierResults || hitCount == 0
        var shown = isFirst ? [] : chapters
        for hit in batch {
            if shown.last?.chapterIndex == hit.chapterIndex, shown.last?.title == hit.chapterTitle {
                shown[shown.count - 1].hits.append(hit)
            } else {
                shown.append(ChapterHits(chapterIndex: hit.chapterIndex, title: hit.chapterTitle, hits: [hit]))
            }
        }
        hitCount = isFirst ? batch.count : hitCount + batch.count
        pending.removeFirst(batch.count)
        chapters = shown
        if isFirst { resultsLimit = nil }
        holdsEarlierResults = false
        if isFirst { resultsShown += 1 }
    }
}
