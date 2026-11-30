import Foundation

/// The units a 后退 / 前进 step is set in (PLAN 8 跳转步长: N × 秒 / 分钟 / 句 / 段 / 字).
public enum SkipUnit: String, Sendable, Hashable, Codable, CaseIterable {
    case second, minute, sentence, paragraph, character

    /// The unit `SeekUnits` moves by.
    public var seekUnit: SeekUnit {
        switch self {
        case .second: .second
        case .minute: .minute
        case .sentence: .sentence
        case .paragraph: .paragraph
        case .character: .character
        }
    }
}

/// One 后退 / 前进 or 大步后退 / 大步前进 step: N of a unit (PLAN 8). Seconds and minutes are
/// listening time at the current speed, as every seek by time is (PLAN 6.11).
///
/// Each unit keeps its own amount (design-2 §3): switching the unit shows that unit's
/// amount, the one the user set for it or else the unit's default for this kind of step.
/// `amounts` holds only what was set (or carried over from build 1, `Storage`).
///
/// Two steps are equal when they behave alike: the same unit, and the same amount in
/// every unit. Whether an amount was set or is a default does not count, nor does the kind
/// beyond the defaults it gives.
public struct SkipStep: Sendable, Hashable, Codable {
    /// Which pair of buttons the step is for; it decides the defaults.
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// 后退 / 前进 ("Go Back", "Go Forward").
        case skip
        /// 大步后退 / 大步前进 ("Big Step Back", "Big Step Forward").
        case bigSkip

        /// The unit a step of this kind starts in.
        public var defaultUnit: SkipUnit {
            switch self {
            case .skip: .second
            case .bigSkip: .minute
            }
        }
    }

    /// What N may be: at least one, and no more than a stepper can offer. 1,000 since
    /// design-2 §3, whose Big Step default in characters is 1,000.
    public static let amountRange = 1...1000

    public let kind: Kind
    public var unit: SkipUnit
    /// The amounts set per unit, each within `amountRange`. A unit without one has its
    /// default (`defaultAmount(_:_:)`).
    public private(set) var amounts: [SkipUnit: Int]

    /// The amount in the current unit: the one set for it, else its default.
    public var amount: Int {
        get { amount(in: unit) }
        set { amounts[unit] = Self.clamped(newValue) }
    }

    /// A step in `unit` with the amounts set per unit; out-of-range amounts are brought
    /// into `amountRange`.
    public init(_ kind: Kind = .skip, unit: SkipUnit? = nil, amounts: [SkipUnit: Int] = [:]) {
        self.kind = kind
        self.unit = unit ?? kind.defaultUnit
        self.amounts = amounts.mapValues(Self.clamped)
    }

    /// A step of `amount` in `unit`: the amount is set for that unit only.
    public init(amount: Int, unit: SkipUnit, kind: Kind = .skip) {
        self.init(kind, unit: unit, amounts: [unit: amount])
    }

    /// The amount the step has in `unit`, set or default.
    public func amount(in unit: SkipUnit) -> Int {
        amounts[unit] ?? Self.defaultAmount(unit, kind)
    }

    /// A unit's amount until the user sets one (design-2 §3).
    public static func defaultAmount(_ unit: SkipUnit, _ kind: Kind) -> Int {
        switch (kind, unit) {
        case (.skip, .second): 30
        case (.skip, .minute): 1
        case (.skip, .sentence): 1
        case (.skip, .paragraph): 1
        case (.skip, .character): 100
        case (.bigSkip, .second): 120
        case (.bigSkip, .minute): 5
        case (.bigSkip, .sentence): 10
        case (.bigSkip, .paragraph): 3
        case (.bigSkip, .character): 1000
        }
    }

    /// The seek this step makes in `direction`.
    public func request(_ direction: SeekDirection) -> SeekRequest {
        SeekRequest(amount: amount, unit: unit.seekUnit, direction: direction)
    }

    /// The step in listening seconds when it is a time (the lock screen's skip interval);
    /// nil for sentences, paragraphs and characters.
    public var seconds: TimeInterval? {
        switch unit {
        case .second: TimeInterval(amount)
        case .minute: TimeInterval(amount) * 60
        case .sentence, .paragraph, .character: nil
        }
    }

    public static func == (lhs: SkipStep, rhs: SkipStep) -> Bool {
        lhs.unit == rhs.unit && SkipUnit.allCases.allSatisfy { lhs.amount(in: $0) == rhs.amount(in: $0) }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(unit)
        for unit in SkipUnit.allCases { hasher.combine(amount(in: unit)) }
    }

    static func clamped(_ amount: Int) -> Int {
        min(max(amount, amountRange.lowerBound), amountRange.upperBound)
    }
}

extension SkipUnit {
    /// How much one tap of a stepper changes an amount in this unit (design-2 §3).
    public var stepperStep: Int {
        switch self {
        case .second: 5
        case .character: 10
        case .minute, .sentence, .paragraph: 1
        }
    }
}

/// What headphone and steering-wheel next / previous do (PLAN 8, 跳转步长; default 段).
public enum TrackStep: String, Sendable, Hashable, Codable, CaseIterable {
    case sentence
    case paragraph
    case chapter
    /// The 后退 / 前进 step (`StepSettings.skip`).
    case skipStep
}

/// The step settings of PLAN 8 (设置 → 朗读 → 跳转步长), with the plan's defaults:
/// 后退 / 前进 30 秒, 大步后退 / 大步前进 5 分钟, headphone next / previous 段.
public struct StepSettings: Sendable, Hashable, Codable {
    /// 后退 / 前进 ("Go Back", "Go Forward").
    public var skip: SkipStep
    /// 大步后退 / 大步前进 ("Big Step Back", "Big Step Forward").
    public var bigSkip: SkipStep
    /// Headphone / steering-wheel next and previous.
    public var track: TrackStep

    /// 30 seconds, and each other unit at its default (design-2 §3).
    public static let defaultSkip = SkipStep(.skip)
    /// 5 minutes, and each other unit at its default (design-2 §3).
    public static let defaultBigSkip = SkipStep(.bigSkip)
    public static let defaultTrack = TrackStep.paragraph

    public init(skip: SkipStep = defaultSkip, bigSkip: SkipStep = defaultBigSkip, track: TrackStep = defaultTrack) {
        self.skip = skip
        self.bigSkip = bigSkip
        self.track = track
    }
}
