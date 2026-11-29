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

/// The one audio graph of PLAN 6.9: player -> time-pitch -> main mixer, connected in the
/// canonical format, and every AVFoundation call made on it.
///
/// Owned and called by `EngineAudioRenderer` only, from inside that actor; it holds no
/// playback logic. The same nodes, connections and calls serve the device and the offline
/// output, so what the offline tests measure is the graph the device runs.
///
/// Four facts about the nodes, measured (docs/spikes/playback-engine.md), shape this
/// type's surface:
/// - `AVAudioPlayerNode.pause()` followed by a start replays or delays the buffer in
///   progress when a time-pitch unit sits behind the player, so the player is only ever
///   started and stopped. Stopping does not disturb what the time-pitch unit holds.
/// - Buffers scheduled without a time on a stopped player begin exactly where the player's
///   output had got to when it is started, so a restart continues without a gap.
/// - `playerTime(forNodeTime:)` raises an Objective-C exception for a render time that is
///   not valid yet, which a fresh engine reports; `playerSampleTime` checks first.
/// - The player node's own clock counts the samples the time-pitch unit has pulled from
///   it, not the frames the engine has put out. On audio hardware (a Mac, the iOS
///   simulator) a player started without a time is placed on that clock by the system.
///   The offline engine places it on the engine's output clock instead, which is the same
///   clock only until the first frame is rendered: `startPlayer` makes up for it, so that
///   `playerSampleTime` means the same thing with both outputs.
final class AudioGraph {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format: AVAudioFormat
    /// What the offline engine renders into; nil for the device output.
    private let offlineBuffer: AVAudioPCMBuffer?
    private var configurationObserver: (any NSObjectProtocol)?
    /// Read offline only: the time-pitch unit was flushed and has not rendered since. With its
    /// next render it sets the player node's clock to the engine's output clock.
    private var timePitchWasFlushed = false
    /// Offline only: the player was started on the engine's output clock and nothing was
    /// rendered since, so the player node's clock is not on it yet and the player's time
    /// is meaningless.
    private var playerTimeIsStale = false
    /// Times the player node was started; a test's way to see a restart, which is
    /// inaudible offline and 30 to 45 ms of silence on hardware.
    private(set) var playerStartCount = 0
    /// Buffers scheduled on the player since it was last stopped, while it was stopped.
    private var buffersOnStoppedPlayer = 0
    /// Buffers the player held when it was last started; a test's way to see the rule of
    /// `schedule`.
    private(set) var buffersAtLastStart = 0

    /// - Parameter onConfigurationChange: called on an arbitrary thread when the engine
    ///   reports that its hardware configuration changed (it has stopped itself by then).
    init(output: GraphOutput, onConfigurationChange: @escaping @Sendable () -> Void) throws(RendererError) {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(CanonicalAudio.sampleRate),
            channels: AVAudioChannelCount(CanonicalAudio.channelCount), interleaved: false)
        else { throw .engineStartFailed(code: Self.unusableFormatCode) }
        self.format = format
        do {
            switch output {
            case .device:
                // Without a route the hardware format has no channels, and connecting to it
                // raises an exception instead of returning an error.
                let hardware = engine.outputNode.outputFormat(forBus: 0)
                guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
                    throw RendererError.engineStartFailed(code: Self.unusableFormatCode)
                }
                offlineBuffer = nil
            case .offline(let maximumFrameCount):
                let capacity = AVAudioFrameCount(max(maximumFrameCount, 0))
                try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: capacity)
                offlineBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: capacity)
            }
            engine.attach(player)
            engine.attach(timePitch)
            try engine.connectNode(player, to: timePitch, format: format)
            try engine.connectNode(timePitch, to: engine.mainMixerNode, format: format)
        } catch let error as RendererError {
            throw error
        } catch {
            throw .engineStartFailed(code: (error as NSError).code)
        }
        engine.prepare()
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onConfigurationChange() }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    /// `kAudioUnitErr_FormatNotSupported`: reported when the output has no usable format.
    private static let unusableFormatCode = -10_868

    // MARK: Engine

    var isEngineRunning: Bool { engine.isRunning }

    func startEngine() throws(RendererError) {
        do {
            try engine.start()
        } catch {
            throw .engineStartFailed(code: (error as NSError).code)
        }
    }

    /// Stops rendering and keeps the hardware set-up, the nodes and what the time-pitch
    /// unit holds (PLAN 7: never `stop()` on a pause).
    func pauseEngine() {
        engine.pause()
    }

    /// The end of this graph: nothing may be called after it.
    func shutDown() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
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
    ///
    /// On hardware the system chooses the start. Offline it would choose the engine's
    /// output time, as a time on the player node's clock: that clock is ahead of the
    /// output by what the time-pitch unit holds and by (rate - 1) x every frame rendered
    /// so far, so the player would count from the wrong sample above 1x and stay silent
    /// until its clock caught up below 1x (measured: 3,712 samples after 10,240 frames at
    /// 0.5x). So the player is started at the node's own last render time. A flushed
    /// time-pitch unit is the exception: its next render moves the node's clock to the
    /// output time, where the system's choice is then right.
    func startPlayer() throws {
        if offlineBuffer != nil {
            if !timePitchWasFlushed, let nodeTime = player.lastRenderTime, nodeTime.isSampleTimeValid {
                try player.playAudio(at: AVAudioTime(sampleTime: nodeTime.sampleTime, atRate: format.sampleRate))
            } else {
                try player.playAudio()
                playerTimeIsStale = true
            }
        } else {
            try player.playAudio()
        }
        playerStartCount += 1
        buffersAtLastStart = buffersOnStoppedPlayer
    }

    /// Unschedules everything and returns the player's timeline to 0.
    func stopPlayer() {
        player.stop()
        buffersOnStoppedPlayer = 0
    }

    /// The sample of the player's own timeline it has delivered up to, in canonical samples
    /// (at 1x, whatever the rate): what was scheduled when it was started begins at 0.
    /// Nil unless the engine is rendering, the player runs and its time means something.
    var playerSampleTime: Int64? {
        guard engine.isRunning, player.isPlaying, !playerTimeIsStale,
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

    // MARK: Time-pitch and level

    var rate: Double {
        get { Double(timePitch.rate) }
        set { timePitch.rate = Float(newValue) }
    }

    /// Drops the audio the time-pitch unit has pulled and not yet put out. The player
    /// must be stopped.
    func flushTimePitch() {
        timePitch.reset()
        timePitchWasFlushed = true
    }

    /// Level of the whole output, 0...1. The mixer moves to a new value over one render
    /// quantum, so a change makes no step.
    var outputVolume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = newValue }
    }

    // MARK: Offline output

    /// Renders up to `frameCount` frames of the offline output (one quantum at most).
    /// Empty when the output is the device or the engine cannot render now.
    func renderOffline(frameCount: Int) -> [Float] {
        guard let offlineBuffer, engine.isRunning, frameCount > 0 else { return [] }
        let frames = min(AVAudioFrameCount(frameCount), offlineBuffer.frameCapacity)
        guard let status = try? engine.renderOffline(frames, to: offlineBuffer), status == .success,
              let channel = offlineBuffer.floatChannelData?[0]
        else { return [] }
        timePitchWasFlushed = false
        playerTimeIsStale = false
        return Array(UnsafeBufferPointer(start: channel, count: Int(offlineBuffer.frameLength)))
    }

    /// Posts the notification the engine posts when its hardware configuration changes.
    /// The offline engine never has such a change; tests use this to exercise the observer.
    func postConfigurationChange() {
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    }
}
