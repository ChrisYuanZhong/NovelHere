import CoreGraphics

/// The room a finger has on the bottom bar while it scrubs (design.md §1.7), in points:
/// what the gain is worked out from.
struct ScrubRoom: Equatable {
    /// The stretched track's drawn line: the width a value of the whole scale spans 1:1.
    var track: CGFloat
    /// From the finger to the bar's leading edge, less the 8-point inset.
    var leading: CGFloat
    /// From the finger to the bar's trailing edge, less the 8-point inset.
    var trailing: CGFloat
}

/// Where the bottom bar is on screen while it scrubs, so the room can be worked out for
/// wherever the finger is: the hold starts from the capsule's center (a long press reports
/// no place), the first drag event moves it to the finger, and a span that grows mid-scrub
/// measures it again where the finger is then.
struct ScrubBar: Equatable {
    /// The bar's leading and trailing edges in the screen's coordinates (left to right).
    var minX: CGFloat
    var maxX: CGFloat
    /// The stretched track's drawn line.
    var track: CGFloat
    /// The finger moving left moves forward.
    var rightToLeft = false

    /// The room is measured this far inside the bar's edges.
    static let edgeInset: CGFloat = 8

    func room(atX x: CGFloat) -> ScrubRoom {
        let left = x - minX - Self.edgeInset
        let right = maxX - x - Self.edgeInset
        return ScrubRoom(track: track, leading: rightToLeft ? right : left, trailing: rightToLeft ? left : right)
    }
}

/// The scrubber's tracking math (design.md §1.7), pure: the dot follows the finger's travel,
/// not its place. Relative and incremental: each move adds the travel times the gain, and
/// travel past an end is lost, so the first movement back leaves the end at once (the
/// owner's rule). The gain is at least 1:1 on the drawn line and just high enough that both
/// ends can be reached from where the hold began. In pages, the page shown steps with a
/// small hysteresis while the dot itself moves continuously.
struct ScrubTracker: Equatable {
    enum Unit: Equatable {
        /// The paged reader: the value is a page index.
        case pages
        /// The scrolling reader: the value is a fraction of the chapter's range.
        case fraction
    }

    enum Event: Equatable {
        /// The page shown changed (pages only).
        case step(Int)
        /// The value newly arrived at the chapter's real start or end.
        case reachedStart, reachedEnd
    }

    let unit: Unit
    /// Pages: 0...reachable; fraction: 0...1.
    private(set) var value: Double
    /// The dot's scale: pages − 1 (estimated while the pages are not all known); fraction: 1,
    /// or 0 when the chapter fits the screen.
    private(set) var upperBound: Double
    /// The value's limit: the known pages − 1; fraction: the upper bound.
    private(set) var reachable: Double
    /// Pages: the page shown, with hysteresis.
    private(set) var page: Int?
    /// Value units per point of finger travel.
    private(set) var gain: Double
    /// The lower bound is the chapter's real start.
    var startIsFinal: Bool
    /// The reachable end is the chapter's real end.
    var endIsFinal: Bool
    /// The finger's last x; nil until the first drag event anchors it.
    private(set) var lastX: CGFloat?

    init(
        unit: Unit, start: Double, upperBound: Double, reachable: Double, startIsFinal: Bool, endIsFinal: Bool,
        room: ScrubRoom, anchoredAt x: CGFloat? = nil
    ) {
        self.unit = unit
        let upper = max(upperBound, 0)
        let reach = min(max(reachable, 0), upper)
        self.upperBound = upper
        self.reachable = reach
        value = min(max(start, 0), reach)
        page = unit == .pages ? Int(min(max(start, 0), reach).rounded()) : nil
        self.startIsFinal = startIsFinal
        self.endIsFinal = endIsFinal
        gain = Self.gain(upperBound: upper, start: min(max(start, 0), reach), room: room)
        lastX = x
    }

    /// The first drag event: the finger's real place, which the next move is measured
    /// from; the gain is worked out again for its room. Nothing moves.
    mutating func anchor(atX x: CGFloat, room: ScrubRoom) {
        lastX = x
        gain = Self.gain(upperBound: upperBound, start: value, room: room)
    }

    /// The finger moved to `x`: the value moves by the travel times the gain, within
    /// 0...reachable. Returns what arrived, if anything.
    mutating func move(toX x: CGFloat, rightToLeft: Bool = false) -> Event? {
        guard let lastX else {
            self.lastX = x
            return nil
        }
        self.lastX = x
        guard upperBound > 0, reachable > 0 else { return nil }
        let travel = Double(x - lastX) * (rightToLeft ? -1 : 1)
        let wasAtStart = value <= 0
        let wasAtEnd = value >= reachable
        value = min(max(value + travel * gain, 0), reachable)
        switch unit {
        case .pages:
            return stepPage()
        case .fraction:
            if value <= 0, !wasAtStart, startIsFinal { return .reachedStart }
            if value >= reachable, !wasAtEnd, endIsFinal, reachable == upperBound { return .reachedEnd }
            return nil
        }
    }

    /// The page follows the value once it is past the midpoint by the hysteresis, or at
    /// either end of what can be reached.
    private mutating func stepPage() -> Event? {
        guard let shown = page else { return nil }
        let isAtEnd = value <= 0 || value >= reachable
        guard isAtEnd || abs(value - Double(shown)) >= 0.5 + hysteresis else { return nil }
        let next = Int(value.rounded())
        guard next != shown else { return nil }
        page = next
        if next == 0, startIsFinal { return .reachedStart }
        if Double(next) == reachable, reachable == upperBound, endIsFinal { return .reachedEnd }
        return .step(next)
    }

    /// More of the chapter is known (a pagination or column report): the scale and the
    /// limit move, the value stays (within the new limit), and the gain is worked out again
    /// for the finger's room now.
    mutating func setBounds(upperBound: Double, reachable: Double, endIsFinal: Bool, room: ScrubRoom) {
        self.upperBound = max(upperBound, 0)
        self.reachable = min(max(reachable, 0), self.upperBound)
        self.endIsFinal = endIsFinal
        value = min(value, self.reachable)
        if let shown = page, Double(shown) > self.reachable { page = Int(self.reachable) }
        gain = Self.gain(upperBound: self.upperBound, start: value, room: room)
    }

    /// The text held still while the range under it moved (a column report in the
    /// scrolling reader): the value is read again from where the text is.
    mutating func setValue(_ value: Double) {
        self.value = min(max(value, 0), reachable)
        if unit == .pages { page = Int(self.value.rounded()) }
    }

    /// Where the dot is drawn on the line, 0...1.
    var dotFraction: Double { upperBound > 0 ? value / upperBound : 1 }

    /// How far past the midpoint between pages the value must go before the page steps:
    /// about 4 points of travel, never more than a tenth of a page.
    var hysteresis: Double { min(0.1, 4 * gain) }

    /// `max(U / track, (U − v) / trailing, v / leading)`: 1:1 on the drawn line near the
    /// middle, faster near an end, just enough that both ends can be reached without
    /// lifting. Every room is at least 1 point.
    static func gain(upperBound: Double, start: Double, room: ScrubRoom) -> Double {
        let track = Double(max(room.track, 1))
        let leading = Double(max(room.leading, 1))
        let trailing = Double(max(room.trailing, 1))
        return max(upperBound / track, (upperBound - start) / trailing, start / leading)
    }
}
