import Foundation
import ListeningContracts
import TTSConfig

/// Numbers of the scheduler's own that no plan section names.
enum SchedulerTuning {
    /// How long planning waits for a chapter of `BookTextSource` before it goes on without
    /// it (`SynthesisScheduler.chapterForPlanning`): a chapter comes in milliseconds unless
    /// its book's text replacements take long, and those have no time limit (decision 121).
    /// As long as the reader waits before it says so.
    static let chapterReadGrace = Duration.seconds(1)
    /// Text requests one pass may start before it looks at the world again.
    static let textsPerRound = 4
    /// Chapters a pass loads, the playhead's included: the next is loaded while the ones
    /// before are covered to their end and the ahead target lies beyond them.
    static let chaptersAhead = 3
    /// A pass loads those chapters at most this many times. Loading waits on the store, and
    /// stored audio that changes meanwhile (a response settles, audio is deleted:
    /// `audioRevision`) leaves what was loaded stale, so it is loaded again before anything
    /// is decided on it. Changes that keep coming would keep it loading: after this many
    /// tries the pass decides nothing, and the pass that follows the change looks again.
    static let chainLoadAttempts = 3
    /// While the store is held (a sink could not be opened, written or ended), it is
    /// checked this often, and at once after a play command or the retry tap
    /// (`SynthesisScheduler.checkHeldStore`).
    static let storeRetrySeconds: TimeInterval = 60
    /// Retention runs at most this often, after pieces are stored.
    static let retentionIntervalSeconds: TimeInterval = 60
    /// Azure's default format: 48 kbit/s, constant bit rate (docs/spikes/azure-measurements.md).
    /// Only the fallback of `bytesPerSecond(of:)` for a format name it cannot read.
    static let audioBytesPerSecond = 6000
    /// A voice's own seconds per character are used once its complete pieces hold this
    /// many characters; the seed before.
    static let measuredCharactersBeforeUse = 200
    /// The measured pace is kept inside this range (design-2 §1.7): seconds of audio per
    /// character at the speed the audio was made, so English at 4× (about 0.016) and slow
    /// Chinese at 0.25× (about 1.0) both fit, the ends of an OpenAI-compatible voice's
    /// 0.25×–4×.
    static let secondsPerCharacterRange = 0.0125...1.6
    /// The first-byte fit's estimate is the p90 of a config's last this many 2xx answers ...
    static let firstByteSamples = 20
    /// ... once it has this many; the seed before.
    static let firstByteSamplesBeforeUse = 3
    /// After a path monitor is (re-)created, nothing is checked or sent until it reports,
    /// for at most this long (rule 1). A Play is no longer held by the seek debounce (F1),
    /// so without this its first pass would run on the `.unknown` path of a monitor that
    /// is about to report none. NWPathMonitor reports its current path at once.
    static let pathReportWaitSeconds: TimeInterval = 0.6

    /// An arriving response's provisional offsets, and the `.audio` event that tells
    /// playback of them, are refreshed at most this often (and once more when it settles):
    /// responses arrive many times faster than they play.
    static let arrivingRefreshSeconds: TimeInterval = 0.5

    /// Bytes per second of audio in a config's output format (design-2 §7.6): 6,000 at
    /// Standard (48 kbit/s), 12,000 at High, 4,000 at Data Saver. Provisional offsets of an
    /// arriving response are refreshed after one second of it, and the store's check
    /// writes as many bytes as the largest piece takes.
    /// An OpenAI-compatible server picks its own bit rate (decision 96): the Standard
    /// figure stands in until the answer's frames say otherwise.
    static func bytesPerSecond(of voice: CloudVoiceConfig) -> Int {
        voice.azure.flatMap { MP3StreamFormat(azureOutputFormat: $0.outputFormat) }?.bytesPerSecond
            ?? audioBytesPerSecond
    }

    static func bytesPerSecond(of azure: AzureVoiceConfig) -> Int {
        bytesPerSecond(of: .azure(azure))
    }
}
