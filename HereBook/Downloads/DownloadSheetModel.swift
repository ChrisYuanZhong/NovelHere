import Foundation
import Listening
import ListeningShared
import Observation
import TTSPlanning

/// The Download sheet's values (design-3 §3.2–§3.7): the listening time as typed text and as
/// a slider, the start, the cellular switch, and the estimate.
///
/// The typed text is the one source of the value. It is parsed on every change with the
/// region's number format ("1,5" where the decimal separator is a comma), so the slider and
/// the estimate follow typing and Download never starts with a stale value. Moving the
/// slider writes the text; typing moves the slider (capped at its top) and leaves the text
/// as typed. The listening time is capped at the rest of the book in `Double`, before any
/// integer, so 1e20 h, a 40-digit string and infinity all mean the rest of the book.
@Observable
final class DownloadSheetModel {
    /// What a tap on Download starts.
    struct Request: Equatable {
        var start: DownloadPlan.Start.Kind
        /// Nil: the rest of the book.
        var hours: Double?
        var allowsCellular: Bool
        var notify: Bool
    }

    /// The listening time the sheet shows first: the last one used, 5 h the first time.
    static let lastHoursKey = "downloads.lastHours"
    /// The last "Use Cellular Data" the person chose, saved only when it was changed in the
    /// sheet; on until then (owner, 2026-11-30, decision 35).
    static let allowsCellularChoiceKey = "downloads.allowsCellularChoice"
    /// Test build 3 saved the switch on every Download, its untouched default (off)
    /// included, so a value there is no choice: it is removed unread, at launch.
    static let buildThreeAllowsCellularKey = "downloads.lastAllowsCellular"

    /// Forgets what test build 3 saved (`buildThreeAllowsCellularKey`).
    static func forgetBuildThreeChoice(in defaults: UserDefaults) {
        defaults.removeObject(forKey: buildThreeAllowsCellularKey)
    }
    static let firstHours = 5.0
    /// The exact estimate waits for the value to rest this long.
    static let exactDelay = Duration.milliseconds(300)

    typealias Estimator = @MainActor (DownloadPlan, DownloadPlan.Start.Kind, Double?, Bool) async -> DownloadPlanEstimate?

    let plan: DownloadPlan
    /// The typed hours, exactly as typed.
    var hoursText: String {
        didSet { if hoursText != oldValue { typed(hoursText) } }
    }
    /// The slider's position in hours (within 0.5...`sliderUpper`).
    private(set) var sliderValue: Double
    var start: DownloadPlan.Start.Kind {
        didSet { if start != oldValue { startChanged() } }
    }
    var allowsCellular: Bool
    var notify: Bool
    /// The latest estimate of the value shown, fast or exact.
    private(set) var estimate: DownloadPlanEstimate?

    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let estimator: Estimator?
    /// The switch as the sheet opened: only a change from it is saved.
    @ObservationIgnored private let openedAllowsCellular: Bool
    @ObservationIgnored private var fastTask: Task<Void, Never>?
    @ObservationIgnored private var exactTask: Task<Void, Never>?
    /// Counts value changes: only the latest one's estimate is shown.
    @ObservationIgnored private var generation = 0

    init(
        plan: DownloadPlan, notify: Bool = true, defaults: UserDefaults = .standard, locale: Locale = .current,
        estimator: Estimator? = nil
    ) {
        self.plan = plan
        self.defaults = defaults
        self.locale = locale
        self.estimator = estimator
        self.notify = notify
        let start = plan.start(plan.defaultStart)?.kind ?? plan.starts.first?.kind ?? plan.defaultStart
        self.start = start
        let allowsCellular = defaults.object(forKey: Self.allowsCellularChoiceKey) as? Bool ?? true
        self.allowsCellular = allowsCellular
        openedAllowsCellular = allowsCellular
        let rest = plan.start(start)?.restOfBookSeconds ?? 0
        let last = defaults.object(forKey: Self.lastHoursKey) as? Double
        let first = (last.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }) ?? Self.firstHours
        let cap = DownloadRange.sliderUpperBound(restOfBookSeconds: rest) ?? DownloadRange.sliderMinimumHours
        let shown = min(first, cap)
        hoursText = Self.format(shown, locale: locale)
        sliderValue = DownloadRange.sliderHours(shown, upper: cap)
    }

    deinit {
        fastTask?.cancel()
        exactTask?.cancel()
    }

    // MARK: - The value

    /// The chosen start's place and its rest of the book.
    var chosenStart: DownloadPlan.Start? {
        plan.start(start) ?? plan.starts.first
    }

    /// Listening seconds from the start to the end of the book, at the job speed.
    var restOfBookSeconds: Double {
        chosenStart?.restOfBookSeconds ?? 0
    }

    /// The slider's top: min(20 h, the rest of the book rounded up to 0.5 h); nil when that
    /// is 0.5 h or less, and the slider is hidden.
    var sliderUpper: Double? {
        DownloadRange.sliderUpperBound(restOfBookSeconds: restOfBookSeconds)
    }

    /// The typed hours, parsed; nil while they are not a positive number.
    var typedHours: Double? {
        DownloadRange.typedHours(hoursText, locale: locale)
    }

    /// Listening seconds the download gets: min(typed, rest of the book); nil while invalid.
    var effectiveSeconds: Double? {
        DownloadRange.effectiveSeconds(hours: typedHours, restOfBookSeconds: restOfBookSeconds)
    }

    /// The typed value reaches the end of the book ("Rest of Book").
    var reachesEndOfBook: Bool {
        guard let typedHours else { return false }
        return !(typedHours * 3600 < restOfBookSeconds)
    }

    /// What Download asks for: nil hours is the rest of the book.
    var requestedHours: Double? {
        reachesEndOfBook ? nil : typedHours
    }

    /// Download is possible: a valid value, and something left from the start.
    var canDownload: Bool {
        guard typedHours != nil, restOfBookSeconds > 0 else { return false }
        return effectiveSeconds.map { $0 > 0 } ?? false
    }

    /// The slider's value with the 0.5 h snap: a move writes the text.
    func slide(to value: Double) {
        guard let upper = sliderUpper else { return }
        let snapped = DownloadRange.sliderHours(value, upper: upper)
        sliderValue = snapped
        let text = Self.format(snapped, locale: locale)
        if text != hoursText { hoursText = text }
    }

    /// Rest of Book: the value becomes the whole rest of the book.
    func chooseRestOfBook() {
        let hours = (restOfBookSeconds / 3600 * 10).rounded(.up) / 10
        hoursText = Self.format(max(hours, DownloadRange.typedStepHours), locale: locale)
    }

    /// The typed text changed: the slider follows (capped at its top) and the estimate.
    private func typed(_ text: String) {
        if let hours = DownloadRange.typedHours(text, locale: locale), let upper = sliderUpper {
            sliderValue = min(max(hours, DownloadRange.sliderMinimumHours), upper)
        }
        valueChanged()
    }

    private func startChanged() {
        if let upper = sliderUpper {
            sliderValue = min(max(typedHours ?? sliderValue, DownloadRange.sliderMinimumHours), upper)
        }
        valueChanged()
    }

    // MARK: - Download

    /// Download (design-3 §3.7): the value as typed (the field writes `hoursText` at every
    /// keystroke), so it is the one on screen even while the field still has the focus;
    /// saves the value, and the cellular switch when it was changed, for next time. Nil when
    /// the value is invalid.
    func request() -> Request? {
        guard canDownload, let typed = typedHours else { return nil }
        if typed.isFinite { defaults.set(typed, forKey: Self.lastHoursKey) }
        if allowsCellular != openedAllowsCellular { defaults.set(allowsCellular, forKey: Self.allowsCellularChoiceKey) }
        return Request(start: start, hours: requestedHours, allowsCellular: allowsCellular, notify: notify)
    }

    // MARK: - The estimate

    /// The fast estimate at once, the exact one 300 ms after the value rests; stale work is
    /// canceled.
    func valueChanged() {
        generation += 1
        let current = generation
        fastTask?.cancel()
        exactTask?.cancel()
        guard let estimator, canDownload else {
            estimate = nil
            return
        }
        let plan = plan
        let start = start
        let hours = requestedHours
        fastTask = Task { [weak self] in
            let fast = await estimator(plan, start, hours, false)
            guard !Task.isCancelled, let self, self.generation == current else { return }
            // An exact estimate of the same value is kept over a fast one.
            if self.estimate?.isExact != true || self.estimate?.hours != hours || self.estimate?.start != start {
                self.estimate = fast
            }
        }
        exactTask = Task { [weak self] in
            try? await Task.sleep(for: Self.exactDelay)
            guard !Task.isCancelled else { return }
            let exact = await estimator(plan, start, hours, true)
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.estimate = exact
        }
    }

    // MARK: - Formatting

    /// Hours as the field shows them: 0–1 fraction digits in the region's format, no grouping.
    static func format(_ hours: Double, locale: Locale) -> String {
        DownloadText.hoursNumber(hours, locale: locale)
    }
}
