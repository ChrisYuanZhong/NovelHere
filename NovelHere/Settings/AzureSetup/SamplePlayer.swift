import AVFAudio
import Listening
import ListeningContracts
import Observation
import OSLog
import SystemAdapters

/// Plays Play Sample's audio (design-2 §7.5) on an engine of its own: the book's renderer
/// is never touched. Before it plays, a book that is heard is paused (not stopped; nothing
/// resumes by itself afterward), and the audio session is activated through the adapter
/// book playback uses (`.playback`, `.spokenAudio`), so there is one definition of the
/// session. Tapping again, leaving the page or closing the sheet stops it.
@Observable
@MainActor
final class SamplePlayer {
    /// A sample is being heard.
    private(set) var isPlaying = false

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var node: AVAudioPlayerNode?
    /// Tells a finished buffer of an earlier sample from the current one.
    @ObservationIgnored private var generation = 0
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
    func play(_ audio: SampleAudio, pauseBook: () async -> Void) async throws {
        stop()
        let played = generation
        await pauseBook()
        guard played == generation else { return }
        try await SystemAudioSession().activate()
        guard played == generation else { return }
        let (engine, node) = try prepared()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(audio.samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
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
        isPlaying = true
    }

    /// Stops the sample, if one plays.
    func stop() {
        generation += 1
        node?.stop()
        engine?.stop()
        isPlaying = false
    }

    private func finished(_ played: Int) {
        guard played == generation else { return }
        isPlaying = false
        engine?.stop()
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
