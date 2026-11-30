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

/// One 后退 / 前进 step: N of a unit (PLAN 8). Seconds and minutes are listening time at
/// the current speed, as every seek by time is (PLAN 6.11).
public struct SkipStep: Sendable, Hashable, Codable {
    /// What N may be: at least one, and no more than a picker can offer.
    public static let amountRange = 1...999

    public var amount: Int {
        didSet { amount = Self.clamped(amount) }
    }
    public var unit: SkipUnit

    public init(amount: Int, unit: SkipUnit) {
        self.amount = Self.clamped(amount)
        self.unit = unit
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

    private static func clamped(_ amount: Int) -> Int {
        min(max(amount, amountRange.lowerBound), amountRange.upperBound)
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

    public static let defaultSkip = SkipStep(amount: 30, unit: .second)
    public static let defaultBigSkip = SkipStep(amount: 5, unit: .minute)
    public static let defaultTrack = TrackStep.paragraph

    public init(skip: SkipStep = defaultSkip, bigSkip: SkipStep = defaultBigSkip, track: TrackStep = defaultTrack) {
        self.skip = skip
        self.bigSkip = bigSkip
        self.track = track
    }
}
