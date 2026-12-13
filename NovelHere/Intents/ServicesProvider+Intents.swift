import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import OSLog

// What every intent does first: wait for the launch (not for a window, the library's list
// or any book to be parsed, PLAN 8 cold start), then call the facade within the deadline.
extension ServicesProvider {
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Intents")

    /// The launched facade; a failed launch is `IntentFailure.launch`.
    func services() async throws(IntentFailure) -> NovelHereServices {
        do throws(LaunchError) {
            return try await ready()
        } catch {
            throw .launch(error)
        }
    }

    /// `work` with the launched facade, within PLAN 8's 5 s deadline (`IntentDeadline`). The
    /// time it took is logged under the intent's name (no book text, no key), which is how a
    /// cold start's time to commit is read in the simulator, and the intent, its option and
    /// its outcome go in the diagnostics log (requests-9), so a device report shows whether
    /// Siri ran it.
    ///
    /// - Parameters:
    ///   - option: the option it runs with (Move, Speed, Switch Voice, Sleep Timer).
    ///   - inForeground: the second try, in the foreground, of an intent whose audio could
    ///     not start in the background (`startingAudio`).
    func perform<Value: Sendable>(
        _ intent: IntentDiagnostic.Intent, option: IntentDiagnostic.Option? = nil, inForeground: Bool = false,
        _ work: @escaping @MainActor (NovelHereServices) async throws(IntentFailure) -> Value
    ) async throws(IntentFailure) -> Value {
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await IntentDeadline.run { () async throws(IntentFailure) -> Value in
            try await work(try await self.services())
        }
        let milliseconds = (clock.now - started) / .milliseconds(1)
        let name = intent.rawValue + (inForeground ? " (foreground)" : "")
        Self.logger.info("\(name, privacy: .public): \(outcome.logText, privacy: .public) after \(milliseconds, format: .fixed(precision: 0)) ms")
        record(outcome.diagnostic(
            intent, option: option, milliseconds: Int(milliseconds.rounded()), inForeground: inForeground))
        return try outcome.value()
    }
}

extension IntentDeadline.Outcome {
    /// What the log says of the outcome: what a play committed to (`PlayStart`), never a
    /// value that could hold book text.
    fileprivate var logText: String {
        switch self {
        case .done(let start as PlayStart): "committed (\(start))"
        case .done: "done"
        case .failed(let failure): "failed (\(failure))"
        case .overdue: "overdue"
        }
    }

    /// The diagnostics log's line for the outcome: names and numbers only, never the value.
    func diagnostic(
        _ intent: IntentDiagnostic.Intent, option: IntentDiagnostic.Option?, milliseconds: Int, inForeground: Bool
    ) -> IntentDiagnostic {
        let outcome: IntentDiagnostic.Outcome
        var reason: (IntentDiagnostic.Failure, code: Int?)?
        switch self {
        case .done: outcome = .done
        case .failed(let failure):
            reason = failure.diagnosticReason
            outcome = reason == nil ? .overdue : .failed
        case .overdue: outcome = .overdue
        }
        return IntentDiagnostic(
            intent, option: option, outcome: outcome, failure: reason?.0, code: reason?.code,
            milliseconds: milliseconds, inForeground: inForeground)
    }
}

extension IntentFailure {
    /// The failure as the diagnostics log names it, with the code that belongs to it (an
    /// `OSStatus`); nil for `.overdue`, which the log records as an outcome of its own.
    var diagnosticReason: (IntentDiagnostic.Failure, code: Int?)? {
        switch self {
        case .launch: (.launch, nil)
        case .chapterNotFound: (.chapterNotFound, nil)
        case .overdue: nil
        case .playback(.noBookOpen): (.noBookOpen, nil)
        case .playback(.bookUnavailable(.unknownBook)): (.unknownBook, nil)
        case .playback(.bookUnavailable(.chapterOutOfRange(_))): (.chapterOutOfRange, nil)
        case .playback(.bookUnavailable(.textUnavailable)): (.textUnavailable, nil)
        case .playback(.bookUnavailable(.storage)): (.storage, nil)
        case .playback(.bookUnavailable(.resourceNotFound)): (.resourceNotFound, nil)
        case .playback(.bookUnavailable(.replacementsUnfinished)): (.replacementsUnfinished, nil)
        case .playback(.sessionActivationFailed(let code)): (.sessionActivationFailed, code)
        case .playback(.renderer(.graphUnavailable(let code))): (.graphUnavailable, code)
        case .playback(.renderer(.engineStartFailed(let code))): (.engineStartFailed, code)
        case .playback(.noVoiceAvailable): (.noVoiceAvailable, nil)
        case .playback(.gaveWay): (.gaveWay, nil)
        }
    }
}

// Each option as the diagnostics log names it: the option's raw value (Sleep Timer's Off is
// `timerOff`).

extension NavigateOption {
    var diagnosticOption: IntentDiagnostic.Option {
        switch self {
        case .goBack: .goBack
        case .goForward: .goForward
        case .bigStepBack: .bigStepBack
        case .bigStepForward: .bigStepForward
        case .lastSentence: .lastSentence
        case .nextSentence: .nextSentence
        case .repeatSentence: .repeatSentence
        case .lastParagraph: .lastParagraph
        case .nextParagraph: .nextParagraph
        case .lastChapter: .lastChapter
        case .nextChapter: .nextChapter
        }
    }
}

extension SpeedOption {
    var diagnosticOption: IntentDiagnostic.Option {
        switch self {
        case .faster: .faster
        case .slower: .slower
        case .normal: .normal
        case .x0_5: .x0_5
        case .x0_75: .x0_75
        case .x1_25: .x1_25
        case .x1_5: .x1_5
        case .x1_75: .x1_75
        case .x2: .x2
        }
    }
}

extension VoiceOption {
    var diagnosticOption: IntentDiagnostic.Option {
        switch self {
        case .primaryCloud: .primaryCloud
        case .nextCloud: .nextCloud
        case .onDevice: .onDevice
        case .automatic: .automatic
        }
    }
}

extension SleepTimerOption {
    var diagnosticOption: IntentDiagnostic.Option {
        switch self {
        case .fifteenMinutes: .fifteenMinutes
        case .thirtyMinutes: .thirtyMinutes
        case .sixtyMinutes: .sixtyMinutes
        case .endOfChapter: .endOfChapter
        case .off: .timerOff
        }
    }
}
