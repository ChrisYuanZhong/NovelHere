#if DEBUG
import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSControl
@testable import NovelHere

/// `-NHFakePath` offline sends nothing (review incident, 2026-12-01): while the fake path
/// says there is no path, a check and a text request fail as on a device with no path, and
/// nothing reaches the real client.
struct DebugOfflineCloudTests {
    final class Recorder: CloudSpeechProvider, ReachabilityProbing {
        let calls = Mutex<[String]>([])
        func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
            calls.withLock { $0.append("synthesize") }
        }
        func cancel(_ id: SynthesisRequestID) { calls.withLock { $0.append("cancel") } }
        func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID) {
            calls.withLock { $0.append("setPriority") }
        }
        func probe(_ request: ProbeRequest) async -> ProbeResult {
            calls.withLock { $0.append("probe") }
            return .answered(status: 401, roundTripSeconds: 0.1)
        }
    }

    struct Clock: TimeSource { func now() -> TimeInterval { 7 } }

    @Test func offlineNothingReachesTheClient() async throws {
        let recorder = Recorder()
        let offline = Mutex(true)
        let cloud = DebugOfflineCloud(inner: recorder, clock: Clock()) { offline.withLock { $0 } }
        let request = ProbeRequest(session: SessionKey(host: HostKey("westus.tts.speech.microsoft.com"), generation: 1))
        #expect(await cloud.probe(request).check == .noPath)
        #expect(recorder.calls.withLock { $0 }.isEmpty, "the check never reached the client")
        // A text request ends as never sent, -1009: what the gate reads as no path.
        let completion = DebugOfflineCloud.noPathCompletion(at: 7)
        #expect(completion.report.urlErrorCode == -1009)
        #expect(!completion.report.requestStarted && !completion.report.bodyFullySent)
        #expect(completion.timing.startedAt == 7)

        offline.withLock { $0 = false }
        #expect(await cloud.probe(request).check != .noPath)
        #expect(recorder.calls.withLock { $0 } == ["probe"])
    }
}
#endif
