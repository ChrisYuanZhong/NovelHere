import Foundation

/// The units a step is set in (PLAN 8 跳转步长: N × 秒 / 分钟 / 句 / 段 / 字).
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

/// One 后退 / 前进 or 跳回 / 跳过 step: N of a unit (PLAN 8). Seconds and minutes are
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
    /// Which pair of moves the step is for, the buttons' or Siri's; it decides the defaults.
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        /// 后退 / 前进 ("Go Back", "Go Forward").
        case skip
        /// 跳回 / 跳过 ("Jump Back", "Jump Forward"; "Big Step" before requests-9).
        case bigSkip
        /// Siri's 后退 / 前进 ("Audiobook Go Back"), with defaults of its own (decision 123).
        case siriSkip
        /// Siri's 跳回 / 跳过 ("Audiobook Jump Back"), with defaults of its own.
        case siriBigSkip

        /// The unit a step of this kind starts in: Go Back / Go Forward moves by sentences,
        /// Jump Back / Jump Forward by minutes (decision 123).
        public var defaultUnit: SkipUnit {
            switch self {
            case .skip, .siriSkip: .sentence
            case .bigSkip, .siriBigSkip: .minute
            }
        }

        /// The buttons' kind of step this is, or this Siri kind's counterpart.
        public var buttonsKind: Kind {
            switch self {
            case .skip, .siriSkip: .skip
            case .bigSkip, .siriBigSkip: .bigSkip
            }
        }
    }

    /// What N may be: at least one, and no more than a stepper can offer. 1,000 since
    /// design-2 §3, whose Jump default in characters is 1,000.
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

    /// This step as a step of `kind` that moves exactly as this one does: every unit's
    /// amount, set or default, is set in the copy, so the other kind's defaults don't show.
    public func copied(as kind: Kind) -> SkipStep {
        SkipStep(kind, unit: unit, amounts: Dictionary(uniqueKeysWithValues: SkipUnit.allCases.map { ($0, amount(in: $0)) }))
    }

    /// The amount the step has in `unit`, set or default.
    public func amount(in unit: SkipUnit) -> Int {
        amounts[unit] ?? Self.defaultAmount(unit, kind)
    }

    /// A unit's amount until the user sets one (design-2 §3). Siri's steps are twice the
    /// buttons' in their default units, 2 sentences and 2 minutes, since each move is a
    /// spoken request; their other units match the buttons' (decision 123).
    public static func defaultAmount(_ unit: SkipUnit, _ kind: Kind) -> Int {
        switch (kind, unit) {
        case (.siriSkip, .sentence): 2
        case (.siriBigSkip, .minute): 2
        case (.siriSkip, _), (.siriBigSkip, _): defaultAmount(unit, kind.buttonsKind)
        case (.skip, .second): 30
        case (.skip, .minute): 1
        case (.skip, .sentence): 1
        case (.skip, .paragraph): 1
        case (.skip, .character): 100
        case (.bigSkip, .second): 120
        case (.bigSkip, .minute): 1
        case (.bigSkip, .sentence): 10
        case (.bigSkip, .paragraph): 3
        case (.bigSkip, .character): 1000
        }
    }

    /// The seek this step makes in `direction`.
    public func request(_ direction: SeekDirection) -> SeekRequest {
        SeekRequest(amount: amount, unit: unit.seekUnit, direction: direction)
    }

    /// The step in listening seconds when it is a time (the number the full player's
    /// go-back and go-forward symbols show); nil for sentences, paragraphs and characters.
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

    /// The amount one stepper tap up or down from `amount` gives: the next whole multiple of
    /// `stepperStep` in that direction, at least 1 and within `SkipStep.amountRange`. So
    /// seconds go 1, 5, 10, 15 (never 1, 6, 11) and back 7, 5, 1.
    public func steppedAmount(from amount: Int, up: Bool) -> Int {
        let step = stepperStep
        let next = up ? (amount / step + 1) * step : ((amount - 1) / step) * step
        return SkipStep.clamped(next)
    }
}

/// Whose steps a move uses (requests-9): the buttons' or Siri's.
public enum StepSource: Sendable, Hashable, CaseIterable {
    /// The full player's go-back and go-forward buttons (a tap goes back or forward, a
    /// touch and hold offers Jump), and Previous / Next everywhere else: the lock screen,
    /// Control Center, CarPlay, the Dynamic Island, headphones, a steering wheel and a car's
    /// fast-forward / rewind.
    case buttons
    /// "Audiobook Go Back", "Audiobook Jump Back" and the same moves run from the
    /// Shortcuts app (`NavigateIntent`).
    case siri
}

/// The step settings of PLAN 8 (设置 → 朗读 → 跳转步长), with the plan's defaults: the
/// buttons and Siri each have a 后退 / 前进 (Go Back / Go Forward) step and a 跳回 / 跳过
/// (Jump Back / Jump Forward) step (requests-9): the buttons' 1 sentence and 1 minute,
/// Siri's 2 sentences and 2 minutes (decision 123). Previous / Next always moves by the
/// buttons' Go Back / Go Forward step.
public struct StepSettings: Sendable, Hashable, Codable {
    /// The buttons' 后退 / 前进 (Go Back / Go Forward): a tap on the full player's go-back
    /// and go-forward buttons, and Previous / Next (the lock screen, Control Center, CarPlay,
    /// the Dynamic Island, headphones, a steering wheel, a car's fast-forward / rewind).
    public var skip: SkipStep
    /// The buttons' 跳回 / 跳过 (Jump Back / Jump Forward; "Big Step" / 大步 before
    /// requests-9): a touch and hold on the full player's go-back and go-forward buttons.
    public var bigSkip: SkipStep
    /// Siri's Go Back / Go Forward ("Audiobook Go Back"), a setting of its own (requests-9).
    public var siriSkip: SkipStep
    /// Siri's Jump Back / Jump Forward ("Audiobook Jump Back").
    public var siriBigSkip: SkipStep

    /// 1 sentence, and each other unit at its default (design-2 §3, decision 123).
    public static let defaultSkip = SkipStep(.skip)
    /// 1 minute, and each other unit at its default (design-2 §3, decision 123).
    public static let defaultBigSkip = SkipStep(.bigSkip)
    /// Siri's: 2 sentences, and each other unit at its default (decision 123).
    public static let defaultSiriSkip = SkipStep(.siriSkip)
    /// Siri's: 2 minutes, and each other unit at its default (decision 123).
    public static let defaultSiriBigSkip = SkipStep(.siriBigSkip)

    public init(
        skip: SkipStep = defaultSkip, bigSkip: SkipStep = defaultBigSkip,
        siriSkip: SkipStep = defaultSiriSkip, siriBigSkip: SkipStep = defaultSiriBigSkip
    ) {
        self.skip = skip
        self.bigSkip = bigSkip
        self.siriSkip = siriSkip
        self.siriBigSkip = siriBigSkip
    }

    /// The Go Back / Go Forward step of `source`.
    public func goStep(_ source: StepSource) -> SkipStep {
        switch source {
        case .buttons: skip
        case .siri: siriSkip
        }
    }

    /// The Jump Back / Jump Forward step of `source`.
    public func jumpStep(_ source: StepSource) -> SkipStep {
        switch source {
        case .buttons: bigSkip
        case .siri: siriBigSkip
        }
    }
}

/// How the full player draws its Go Back / Go Forward pair (requests-10 decision 66; Skip
/// Steps → Buttons → Button Style). The look only: both move by the buttons' Go Back / Go
/// Forward step, and VoiceOver reads the same labels in both.
public enum StepButtonStyle: String, Sendable, Hashable, Codable, CaseIterable {
    /// ◀◀ ▶▶ (`backward.fill` / `forward.fill`), with no number: the default.
    case arrows
    /// The circular arrows, numbered with the step's seconds when SF Symbols draws them
    /// (`gobackward.30`), else plain.
    case circularArrows

    public static let `default` = StepButtonStyle.arrows
}

/// Short sentences and paragraphs (decision 92): a backward sentence or paragraph step, and
/// Repeat Sentence, passes over one that lasts less than `shorterThan` seconds of 1× audio, as
/// if it were part of the one before it; forward steps count every unit ("嗯。" goes with what precedes it). Durations are stored
/// audio where there is some, else estimated from the text, as for time steps; both are
/// measured at 1× so the speed does not change which units are short.
///
/// A run of short units is passed over only while it adds up to `limit` seconds of 1× audio
/// at most: the unit that would take it past the limit counts, so a long list of short lines
/// can still be stepped through. The first sentence or paragraph of a chapter always counts.
public struct ShortUnitSkipping: Sendable, Hashable {
    /// Seconds of 1× audio; 0 turns skipping off.
    public var shorterThan: TimeInterval
    /// Seconds of 1× audio a run of short units passed over may add up to.
    public var limit: TimeInterval

    public init(shorterThan: TimeInterval, limit: TimeInterval) {
        self.shorterThan = shorterThan.isFinite ? max(shorterThan, 0) : 0
        self.limit = limit.isFinite ? max(limit, 0) : 0
    }

    public static let off = ShortUnitSkipping(shorterThan: 0, limit: 0)
    public static let defaultShorterThan: TimeInterval = 2
    public static let defaultLimit: TimeInterval = 10
    public static let `default` = ShortUnitSkipping(shorterThan: defaultShorterThan, limit: defaultLimit)
    /// The settings' choices: 0 (off) to 5 s by 0.5 s, and 0 to 60 s by 5 s.
    public static let shorterThanRange: ClosedRange<Double> = 0...5
    public static let shorterThanStep: Double = 0.5
    public static let limitRange: ClosedRange<Double> = 0...60
    public static let limitStep: Double = 5
}
