import AzureTTS
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import Synchronization
import TTSConfig
import TTSControl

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

/// The one-off calls of the setup and the editor (design-2 §7.4) on a scripted network: it
/// counts every request that would reach Azure, keyed or keyless, and reads the key of a
/// keyed one from the secret store at send time, as `AzureOneOffClient` does (the key then
/// exists only in that request's header, `sentKeys`). Nothing touches the network.
final class ScriptedOneOff: OneOffCloudCalling {
    enum Kind: Sendable, Equatable {
        case voiceList(host: String)
        case sample(text: String, voice: String, serverRate: String?)
        case regionCheck(host: String)
    }

    struct Sent: Sendable {
        let kind: Kind
        /// The key the request's header would carry; nil for the keyless check.
        let key: String?
    }

    private struct State {
        var secrets: (any SecretStore)?
        var sent: [Sent] = []
        var voiceList: OneOffListAnswer
        var sample: OneOffResponse
        var regionCheck = OneOffResponse(outcome: .httpStatus(401), status: 401)
    }

    private let state: Mutex<State>

    init(voices: [AzureVoiceInfo] = ScriptedOneOff.voices, sampleAudio: Data = ScriptedOneOff.sampleAudio) {
        state = Mutex(State(
            voiceList: OneOffListAnswer(
                response: OneOffResponse(outcome: .complete, status: 200, contentType: "application/json"), voices: voices),
            sample: OneOffResponse(outcome: .complete, status: 200, contentType: "audio/mpeg", body: sampleAudio)))
    }

    /// What the facade's factory calls: the store the facade reads keys from.
    func bound(to secrets: any SecretStore) -> ScriptedOneOff {
        state.withLock { $0.secrets = secrets }
        return self
    }

    var sent: [Sent] { state.withLock { $0.sent } }

    /// The keys the requests' headers carried, keyless checks left out.
    var sentKeys: [String] { sent.compactMap(\.key) }

    func answerVoiceList(_ answer: OneOffListAnswer) { state.withLock { $0.voiceList = answer } }
    func answerSample(_ answer: OneOffResponse) { state.withLock { $0.sample = answer } }
    func answerRegionCheck(_ answer: OneOffResponse) { state.withLock { $0.regionCheck = answer } }

    func fetchVoiceList(host: String, secret: SecretReference) async -> OneOffListAnswer {
        guard let key = readKey(secret) else {
            return OneOffListAnswer(response: OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable))
        }
        return state.withLock { state in
            state.sent.append(Sent(kind: .voiceList(host: host), key: key))
            return state.voiceList
        }
    }

    func fetchSample(text: String, config: AzureVoiceConfig, secret: SecretReference) async -> OneOffResponse {
        guard let key = readKey(secret) else {
            return OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable)
        }
        return state.withLock { state in
            state.sent.append(Sent(kind: .sample(text: text, voice: config.voice, serverRate: config.serverRate), key: key))
            return state.sample
        }
    }

    func checkRegion(host: String) async -> OneOffResponse {
        state.withLock { state in
            state.sent.append(Sent(kind: .regionCheck(host: host), key: nil))
            return state.regionCheck
        }
    }

    private func readKey(_ secret: SecretReference) -> String? {
        let store = state.withLock { $0.secrets }
        return (try? store?.secrets(for: secret))??.primary
    }

    /// Three voices of a region: the setup's default, a voice with styles and roles, and a
    /// Fixed Speed voice.
    static let voices: [AzureVoiceInfo] = {
        let json = """
            [{"ShortName":"zh-CN-XiaoxiaoMultilingualNeural","DisplayName":"Xiaoxiao Multilingual","LocalName":"晓晓 多语言",
              "Gender":"Female","Locale":"zh-CN","VoiceType":"Neural","Status":"GA","StyleList":["cheerful","sad"],
              "SecondaryLocaleList":["en-US"],"VoiceTag":{"ModelSeries":["Multilingual"]}},
             {"ShortName":"zh-CN-YunxiNeural","DisplayName":"Yunxi","LocalName":"云希","Gender":"Male","Locale":"zh-CN",
              "VoiceType":"Neural","Status":"GA","StyleList":["narration-relaxed"],"RolePlayList":["Boy","Narrator"]},
             {"ShortName":"zh-CN-Xiaoxiao:DragonHDLatestNeural","DisplayName":"Xiaoxiao Dragon HD Latest","Locale":"zh-CN",
              "VoiceType":"NeuralHD","Status":"GA","StyleList":["cheerful"]}]
            """
        return (try? AzureVoiceInfo.decodeList(Data(json.utf8))) ?? []
    }()

    /// Real Azure audio (`Fixtures/A_80_run1.mp3`): a sample answer that decodes and is audible.
    static let sampleAudio: Data = (try? Data(contentsOf: TestContent.fixtures.appendingPathComponent("A_80_run1.mp3"))) ?? Data()
}
