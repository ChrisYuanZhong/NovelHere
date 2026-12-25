import AudioToolbox
import AVFAudio
import Foundation
import ListeningContracts

/// Where the graph's audio goes.
enum GraphOutput: Sendable, Equatable {
    /// The audio hardware of the current route.
    case device
    /// Nowhere: the caller pulls rendered samples (the engine's manual rendering mode), in
    /// quanta of at most `maximumFrameCount` frames. No audio hardware is touched.
    case offline(maximumFrameCount: Int)
}

/// The one audio graph of PLAN 6.9: player -> limiter -> main mixer, connected in the canonical
/// format, and every AVFoundation call made on it. The renderer plays at 1x (the speed is
/// a synthesis setting), so there is no time-pitch unit: the mixer pulls the player's
/// samples as they are put out.
///
/// The peak limiter is for Book Volume (decision 151): its gain is the boost. Without a boost
/// it is bypassed, so the audio passes untouched; it stays in the graph, because a graph made
/// anew would start the sentence again whenever Play with Other Apps is switched.
///
/// Owned and called by `EngineAudioRenderer` only, from inside that actor; it holds no
/// playback logic. The same nodes, connections and calls serve the device and the offline
/// output, so what the offline tests measure is the graph the device runs.
///
/// Three facts about the nodes, measured (docs/spikes/playback-engine.md), shape this
/// type's surface:
/// - The player is only ever started and stopped, never paused: a stop gives back
///   exactly what it had not delivered, and buffers scheduled without a time on a stopped
///   player begin where its output had got to when it is started, so a restart continues
///   without a gap.
/// - `playerTime(forNodeTime:)` raises an Objective-C exception for a render time that is
///   not valid yet, which a fresh engine reports; `playerSampleTime` checks first.
/// - A player started without a time is placed on the clock of the node that pulls it,
///   here the mixer's, which is the output's: by the system on audio hardware, on the
///   engine's output clock offline. So `playerSampleTime` means the same thing with both
///   outputs.
final class AudioGraph {
    private let engine = AVAudioEngine()
    private var initialOutputRate: Double?
    private var initialOutputChannels: Int?
    private let player = AVAudioPlayerNode()
    /// Book Volume's gain and limiter; bypassed without a boost.
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let format: AVAudioFormat
    /// What the offline engine renders into; nil for the device output.
    private let offlineBuffer: AVAudioPCMBuffer?
    private var configurationObserver: (any NSObjectProtocol)?
    /// Times the player node was started; a test's way to see a restart, which is
    /// inaudible offline and 30 to 45 ms of silence on hardware.
    private(set) var playerStartCount = 0
    /// Buffers scheduled on the player since it was last stopped, while it was stopped.
    private var buffersOnStoppedPlayer = 0
    /// Buffers the player held when it was last started; a test's way to see the rule of
    /// `schedule`.
    private(set) var buffersAtLastStart = 0

    /// - Parameters:
    ///   - boost: Book Volume in decibels; nil for none (`setBoost`).
    ///   - onConfigurationChange: called on an arbitrary thread when the engine reports that
    ///     its hardware configuration changed (it has stopped itself by then).
    init(
        output: GraphOutput, boost: Double? = nil, onConfigurationChange: @escaping @Sendable () -> Void
    ) throws(RendererError) {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(CanonicalAudio.sampleRate),
            channels: AVAudioChannelCount(CanonicalAudio.channelCount), interleaved: false)
        else { throw .graphUnavailable(code: Self.unusableFormatCode) }
        self.format = format
        do {
            switch output {
            case .device:
                // Without a route the hardware format has no channels, and connecting to it
                // raises an exception instead of returning an error.
                let hardware = engine.outputNode.outputFormat(forBus: 0)
                guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
                    throw RendererError.graphUnavailable(code: Self.unusableFormatCode)
                }
                initialOutputRate = hardware.sampleRate
                initialOutputChannels = Int(hardware.channelCount)
                offlineBuffer = nil
            case .offline(let maximumFrameCount):
                let capacity = AVAudioFrameCount(max(maximumFrameCount, 0))
                try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: capacity)
                offlineBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: capacity)
            }
            engine.attach(player)
            engine.attach(limiter)
            let chain: [AVAudioNode] = [player, limiter, engine.mainMixerNode]
            for (source, destination) in zip(chain, chain.dropFirst()) {
                if #available(iOS 27, macOS 27, *) {
                    try engine.connectNode(source, to: destination, format: format)
                } else {
                    // Before iOS 27 the connection cannot throw; the hardware format was
                    // checked above, which is what makes it raise.
                    engine.connect(source, to: destination, format: format)
                }
            }
        } catch let error as RendererError {
            throw error
        } catch {
            throw .graphUnavailable(code: (error as NSError).code)
        }
        setBoost(boost)
        engine.prepare()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onConfigurationChange() }
    }

    deinit {
        shutDown()
    }

    /// Reported when the output has no usable format.
    private static let unusableFormatCode = Int(kAudioUnitErr_FormatNotSupported)

    // MARK: Engine

    var isEngineRunning: Bool { engine.isRunning }

    private var successfulStarts = 0

    func startEngine(diagnostics: (any DiagnosticsSink)?) throws(RendererError) {
        let began = ProcessInfo.processInfo.systemUptime
        do {
            try engine.start()
        } catch {
            recordStart(diagnostics, began: began, error: error as NSError)
            throw .engineStartFailed(code: (error as NSError).code)
        }
        recordStart(diagnostics, began: began, error: nil)
        successfulStarts += 1
        #if DEBUG
        if debugOutputIsLost { stopOutputUnit() }
        #endif
    }

    private func recordStart(_ sink: (any DiagnosticsSink)?, began: TimeInterval, error: NSError?) {
        #if os(iOS)
        guard let sink else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        let session = AVAudioSession.sharedInstance()
        var entry = LifecycleDiagnostic(.engineStartAttempt, code: error?.code, seconds: elapsed,
                                        mixes: session.categoryOptions.contains(.mixWithOthers))
        entry.engineStart = .init(
            previousStarts: successfulStarts, sampleRate: session.sampleRate,
            channels: session.outputNumberOfChannels, otherPlaying: session.isOtherAudioPlaying,
            primaryPlaying: session.secondaryAudioShouldBeSilencedHint, error: error)
        let output = engine.outputNode.outputFormat(forBus: 0)
        entry.engineStart?.initialOutputRate = initialOutputRate
        entry.engineStart?.initialOutputChannels = initialOutputChannels
        entry.engineStart?.outputRate = output.sampleRate.isFinite ? output.sampleRate : nil
        entry.engineStart?.outputChannels = Int(output.channelCount)
        sink.record(.lifecycle(entry))
        #endif
    }

    /// Stops rendering and keeps the hardware set-up and the nodes (PLAN 7: never `stop()`
    /// on a pause).
    func pauseEngine() {
        engine.pause()
    }

    /// The end of this graph: nothing may be called after it.
    func shutDown() {
        // The observer is installed last in init and removed on explicit shutdown.
        guard let observer = configurationObserver else { return }
        NotificationCenter.default.removeObserver(observer)
        configurationObserver = nil
        player.stop()
        engine.stop()
    }

    // MARK: Player

    var isPlayerRunning: Bool { player.isPlaying }

    /// Starts the stopped player: its sample time 0 is the first sample of what was
    /// scheduled on it, which follows what it had delivered before without a gap. Until
    /// that sample is due `playerSampleTime` is negative (hardware, where the start lies a
    /// render quantum ahead) or nil. Throws when the engine is not running.
    func startPlayer() throws {
        #if DEBUG
        if debugOutputIsLost { throw NSError(domain: NSOSStatusErrorDomain, code: Self.lostOutputCode) }
        #endif
        if #available(iOS 27, macOS 27, *) {
            try player.playAudio()
        } else {
            // Before iOS 27 `play()` raises an exception instead of throwing when the engine
            // is not running.
            guard engine.isRunning else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_Uninitialized))
            }
            player.play()
        }
        playerStartCount += 1
        buffersAtLastStart = buffersOnStoppedPlayer
    }

    /// Unschedules everything and returns the player's timeline to 0.
    func stopPlayer() {
        player.stop()
        buffersOnStoppedPlayer = 0
    }

    /// The sample of the player's own timeline it has delivered up to, in canonical samples:
    /// what was scheduled when it was started begins at 0. Nil unless the engine is
    /// rendering, the player runs and its time means something.
    var playerSampleTime: Int64? {
        guard engine.isRunning, player.isPlaying,
              let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime), playerTime.isSampleTimeValid
        else { return nil }
        return playerTime.sampleTime
    }

    /// Appends `count` canonical samples, written by `fill`, behind everything scheduled.
    ///
    /// The first audio scheduled on a stopped player goes in as two buffers. A buffer
    /// appended to a running player that is playing its last buffer reaches the render
    /// only after some wall-clock time; one appended while another buffer is still queued
    /// behind the current one is taken in time (measured offline,
    /// docs/spikes/playback-engine.md). A player started on a single buffer is on its last
    /// one at once, so the first top-up after every restart was exposed: in a loaded test
    /// process the offline render outran it and left a gap of 400 frames.
    func schedule(count: Int, fill: (UnsafeMutablePointer<Float>) -> Void) {
        guard count > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channel = buffer.floatChannelData?[0]
        else { return }
        fill(channel)
        let isStopped = !player.isPlaying
        let tail = isStopped && buffersOnStoppedPlayer == 0 ? count / 2 : 0
        if tail > 0, let second = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(tail)),
           let secondChannel = second.floatChannelData?[0] {
            secondChannel.update(from: channel + (count - tail), count: tail)
            second.frameLength = AVAudioFrameCount(tail)
            buffer.frameLength = AVAudioFrameCount(count - tail)
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            player.scheduleBuffer(second, at: nil, options: [], completionHandler: nil)
            buffersOnStoppedPlayer += 2
        } else {
            buffer.frameLength = AVAudioFrameCount(count)
            player.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
            if isStopped { buffersOnStoppedPlayer += 1 }
        }
    }

    // MARK: Level

    /// Level of the whole output, 0...1. The mixer moves to a new value over one render
    /// quantum, so a change makes no step.
    var outputVolume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    /// Book Volume in decibels; nil: the audio passes untouched.
    func setBoost(_ decibels: Double?) {
        AudioUnitSetParameter(
            limiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0,
            AudioUnitParameterValue(decibels ?? 0), 0)
        limiter.bypass = decibels == nil
    }

    #if DEBUG
    // MARK: The lost output's harness

    /// The output was lost behind the engine's back (`debugLoseOutput`).
    private(set) var debugOutputIsLost = false

    /// What the simulator's audio I/O answered when it would not start again.
    private static let lostOutputCode = Int(kAudioQueueErr_CannotStartYet)

    /// Loses the output without telling the engine, as the simulator's was lost when the
    /// Mac's output device changed (`EngineAudioRenderer.DebugOutputLoss`): the output unit
    /// is stopped and nothing is posted. On a Mac the engine goes on saying it runs; in the
    /// iOS simulator it pauses itself ("iounit stopped unexpectedly"); its clock stands
    /// still either way. Every later start of the engine is stopped the same way, a start of
    /// the player fails (the simulator's failed after 5 s), and the offline output renders
    /// nothing.
    func debugLoseOutput() {
        debugOutputIsLost = true
        stopOutputUnit()
    }

    private func stopOutputUnit() {
        guard offlineBuffer == nil else { return }
        // `withAudioUnit` lends the unit for the call (`audioUnit` is deprecated in iOS 27).
        if #available(iOS 27, macOS 27, *) {
            engine.outputNode.withAudioUnit { unit in
                if let unit { AudioOutputUnitStop(unit) }
            }
        } else if let unit = engine.outputNode.audioUnit {
            AudioOutputUnitStop(unit)
        }
    }
    #endif

    // MARK: Offline output

    /// Renders up to `frameCount` frames of the offline output (one quantum at most).
    /// Empty when the output is the device or the engine cannot render now.
    func renderOffline(frameCount: Int) -> [Float] {
        guard let offlineBuffer, engine.isRunning, frameCount > 0 else { return [] }
        #if DEBUG
        if debugOutputIsLost { return [] }
        #endif
        let frames = min(AVAudioFrameCount(frameCount), offlineBuffer.frameCapacity)
        guard let status = try? engine.renderOffline(frames, to: offlineBuffer), status == .success,
              let channel = offlineBuffer.floatChannelData?[0]
        else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(offlineBuffer.frameLength)))
    }

    /// Posts the notification the engine posts when its hardware configuration changes.
    /// The offline engine never has such a change; tests use this to exercise the observer.
    func postConfigurationChange() {
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    }
}
