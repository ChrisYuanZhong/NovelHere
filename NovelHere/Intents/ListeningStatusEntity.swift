import AppIntents
import Foundation

/// PLAN 8 `GetStatus` for automations: the figures of `StatusSummary` as values a shortcut
/// can test and pass on. The chapter is its title and the number that title gives
/// (`ChapterNaming`), so a shortcut can hand the number to `GoToChapter`. Made per request,
/// never stored (a transient entity).
struct ListeningStatusEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Listening Status"

    @Property(title: "Book") var book: BookEntity?
    /// The title, or "Chapter N" for a chapter without one.
    @Property(title: "Chapter Title") var chapterTitle: String
    /// Nil for a chapter whose title gives no number (a cover, a volume page).
    @Property(title: "Chapter Number") var chapterNumber: Int?
    @Property(title: "Percent Complete") var percentComplete: Int
    @Property(title: "Time Left in Chapter") var chapterTimeLeft: Measurement<UnitDuration>
    @Property(title: "Time Left in Book") var bookTimeLeft: Measurement<UnitDuration>
    @Property(title: "Playing") var isPlaying: Bool
    @Property(title: "Speed") var speed: Double
    /// Nil while the on-device voice reads (`StatusSummary.cloud`).
    @Property(title: "Server Audio Ready") var cloudAudioReady: Measurement<UnitDuration>?
    @Property(title: "Characters Used This Month") var charactersUsed: Int?
    @Property(title: "Monthly Allowance") var monthlyAllowance: Int?

    init() {
        chapterTitle = ""
        percentComplete = 0
        chapterTimeLeft = Measurement(value: 0, unit: .minutes)
        bookTimeLeft = Measurement(value: 0, unit: .minutes)
        isPlaying = false
        speed = 1
    }

    /// `locale`: the request's, for the name of a chapter without a title.
    init(_ summary: StatusSummary, book: BookEntity?, locale: Locale) {
        self.init()
        self.book = book
        chapterTitle = summary.chapter.spoken(in: locale)
        chapterNumber = summary.chapter.number
        percentComplete = Int((summary.bookFraction * 100).rounded())
        chapterTimeLeft = Self.minutes(summary.chapterTimeLeft)
        bookTimeLeft = Self.minutes(summary.bookTimeLeft)
        isPlaying = summary.isPlaying
        speed = summary.speed
        cloudAudioReady = summary.cloud.map { Self.minutes($0.bufferedAhead) }
        charactersUsed = summary.cloud?.charactersUsed
        monthlyAllowance = summary.cloud?.monthlyAllowance
    }

    var displayRepresentation: DisplayRepresentation {
        let title = book?.title ?? ""
        return DisplayRepresentation(title: "\(title)", subtitle: "\(chapterTitle)")
    }

    private static func minutes(_ duration: Duration) -> Measurement<UnitDuration> {
        Measurement(value: Double(duration.components.seconds) / 60, unit: .minutes)
    }
}
