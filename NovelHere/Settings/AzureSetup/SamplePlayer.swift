import AVFAudio
import Listening
import ListeningContracts
import Observation
import OSLog

/// Plays Play Sample's audio (design-2 §7.5) on an engine of its own: the book's renderer
/// is never touched. Before it plays, a book that is heard is paused (not stopped; nothing
/// resumes by itself afterward), and the audio session is activated through the adapter
/// book playback uses (`.playback`, `.spokenAudio`), so there is one definition of the
/// session. Tapping again, leaving the page or closing the sheet stops it, and so does what
/// silences it: a call, or an output change that stops the engine. The session is given back
/// when the sample ends (`SampleAudioHold`).
@Observable
@MainActor
final class SamplePlayer {
    /// A sample is being heard.
    private(set) var isPlaying = false

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var node: AVAudioPlayerNode?
    /// The audio session, from the start of a play to its end.
    @ObservationIgnored private var hold: SampleAudioHold?
    /// Tells a finished buffer of an earlier sample from the current one.
    @ObservationIgnored private var generation = 0
    /// Hear what silences the sample while it plays.
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    private static let format = AVAudioFormat(
        standardFormatWithSampleRate: Double(CanonicalAudio.sampleRate), channels: AVAudioChannelCount(CanonicalAudio.channelCount))!

    init() {
        #if DEBUG
            SamplePlayerLog.logger.debug("SamplePlayer init")
        #endif
    }

    deinit {
        #if DEBUG
            SamplePlayerLog.logger.debug("SamplePlayer deinit")
        #endif
    }

    /// Plays `audio` (canonical PCM, 24 kHz mono) from its start, replacing a sample that
    /// plays. `pauseBook` runs first; it pauses a book that is heard. A `stop()` or another
    /// `play` while it waits for the book or the session wins: this one then returns
    /// without playing.
    func play(_ audio: SampleAudio, hold: SampleAudioHold, pauseBook: () async -> Void) async throws {
        stop()
        self.hold = hold
        let played = generation
        await pauseBook()
        guard played == generation else { return }
        do {
            try await hold.activate()
            guard played == generation else { return }
            try start(audio, played: played)
        } catch {
            if played == generation { stop() }
            throw error
        }
    }

    private func start(_ audio: SampleAudio, played: Int) throws {
        let (engine, node) = try prepared()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(audio.samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            stop()
            return
        }
        buffer.frameLength = AVAudioFrameCount(audio.samples.count)
        audio.samples.withUnsafeBufferPointer { samples in
            if let base = samples.baseAddress { channel.update(from: base, count: samples.count) }
        }
        if !engine.isRunning { try engine.start() }
        node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.finished(played) }
        }
        if #available(iOS 27, *) {
            try node.playAudio()
        } else {
            node.play() // The engine was started above, so this cannot raise.
        }
        observe(engine, played: played)
        isPlaying = true
    }

    /// Stops the sample, if one plays.
    func stop() {
        generation += 1
        removeObservers()
        node?.stop()
        engine?.stop()
        isPlaying = false
        endHold()
    }

    private func finished(_ played: Int) {
        guard played == generation else { return }
        isPlaying = false
        removeObservers()
        engine?.stop()
        endHold()
    }

    private func endHold() {
        hold?.end()
        hold = nil
    }

    /// Stops the sample `played` when the system silences it, so its button does not go on
    /// offering to stop a sample nobody hears.
    private func observe(_ engine: AVAudioEngine, played: Int) {
        removeObservers()
        let center = NotificationCenter.default
        // iOS 27 deprecates the interruption notification for this one (`SystemSessionEvents`).
        let interruption = if #available(iOS 27, *) {
            AVAudioSession.didBecomeInactiveNotification
        } else {
            AVAudioSession.interruptionNotification
        }
        observers = [
            center.addObserver(forName: interruption, object: nil, queue: nil) { [weak self] notification in
                guard Self.silences(notification) else { return }
                Task { @MainActor in self?.silenced(played) }
            },
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.configurationChanged(played) }
            },
        ]
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    private func silenced(_ played: Int) {
        guard played == generation else { return }
        stop()
    }

    /// The engine stops itself when the output's format changes. One that still runs plays
    /// on: the change came from its own start.
    private func configurationChanged(_ played: Int) {
        guard engine?.isRunning == false else { return }
        silenced(played)
    }

    /// Whether an audio session notification says the session was silenced: any but an
    /// interruption's end.
    nonisolated static func silences(_ notification: Notification) -> Bool {
        guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return true }
        return type == AVAudioSession.InterruptionType.began.rawValue
    }

    /// The engine and its player node, made once.
    private func prepared() throws -> (AVAudioEngine, AVAudioPlayerNode) {
        if let engine, let node { return (engine, node) }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        if #available(iOS 27, *) {
            try engine.connectNode(node, to: engine.mainMixerNode, format: Self.format)
        } else {
            engine.connect(node, to: engine.mainMixerNode, format: Self.format)
        }
        engine.prepare()
        self.engine = engine
        self.node = node
        return (engine, node)
    }
}

#if DEBUG
    enum SamplePlayerLog {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "SamplePlayer")
    }
#endif
