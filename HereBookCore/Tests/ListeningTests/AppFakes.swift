import Foundation
import ListeningContracts
import ListeningCoordinator
import Synchronization

// The app's side of the facade (the audio session, Now Playing, remote commands,
// background tasks, the on-device voices) as recorders. The app target has the real ones.

final class RecordingSession: AudioSessionControlling {
    private let counts = Mutex((activations: 0, deactivations: 0))

    func activate() async throws(AudioSessionError) {
        counts.withLock { $0.activations += 1 }
    }

    func deactivate() async {
        counts.withLock { $0.deactivations += 1 }
    }

    var activations: Int { counts.withLock { $0.activations } }
}

final class RecordingNowPlaying: NowPlayingPublishing {
    private let published = Mutex<[NowPlayingInfo]>([])

    func publish(_ info: NowPlayingInfo) async {
        published.withLock { $0.append(info) }
    }

    func clear() async {}

    var infos: [NowPlayingInfo] { published.withLock { $0 } }
}

final class RecordingRemoteCommands: RemoteCommandConfiguring {
    func configure(_ configuration: RemoteCommandConfiguration) async {}
}

final class RecordingBackgroundTasks: BackgroundTaskRunning {
    private let state = Mutex((next: 1, open: Set<Int>()))

    func begin(onExpiration: @escaping @Sendable () -> Void) async -> BackgroundTaskID? {
        state.withLock { state in
            defer { state.next += 1 }
            state.open.insert(state.next)
            return BackgroundTaskID(rawValue: state.next)
        }
    }

    func end(_ task: BackgroundTaskID) async {
        _ = state.withLock { $0.open.remove(task.rawValue) }
    }
}

/// One installed zh-CN voice that renders 0.1 s of a quiet tone per character, and records
/// what it was asked to say.
final class ScriptedLocalVoices: LocalVoiceProvider {
    static let voice = LocalVoice(id: "test.voice.zh-CN.compact", name: "Tingting", language: "zh-CN", quality: .compact)
    static let samplesPerCharacter = CanonicalAudio.sampleRate / 10

    private let spoken = Mutex<[String]>([])

    func installedVoices() async -> [LocalVoice] {
        [Self.voice]
    }

    func render(_ text: String, voiceID: String) async throws -> PCMChunk {
        try Task.checkCancellation()
        guard voiceID == Self.voice.id else { throw LocalVoiceError.voiceNotInstalled }
        let count = text.count * Self.samplesPerCharacter
        spoken.withLock { $0.append(text) }
        let samples = (0..<count).map { Float(0.05 * sin(Double($0) * 2 * .pi * 220 / Double(CanonicalAudio.sampleRate))) }
        return PCMChunk(samples: samples)
    }

    var renders: [String] { spoken.withLock { $0 } }
}

/// An audio session whose `activate` waits while the test holds it closed: a command that
/// plays then keeps the coordinator's gate.
final class GatedSession: AudioSessionControlling {
    private let state = Mutex((isClosed: false, waiting: 0))

    func close() { state.withLock { $0.isClosed = true } }
    func open() { state.withLock { $0.isClosed = false } }
    var waiting: Int { state.withLock { $0.waiting } }

    func activate() async throws(AudioSessionError) {
        state.withLock { $0.waiting += 1 }
        defer { state.withLock { $0.waiting -= 1 } }
        for _ in 0..<5_000 where state.withLock({ $0.isClosed }) {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    func deactivate() async {}
}
