import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// How events reach the receiver, and that nothing but `cancel` ends a transfer.
@Suite(.timeLimit(.minutes(1)))
struct DeliveryTests {
    static let audio = Fake.audio(14_400)
    static let firstPart = audio.prefix(7_200)
    static let secondPart = audio.suffix(7_200)

    /// Answers every POST with `audio` in two chunks and holds the second one back until
    /// `release` is open; `allSent` opens when a response was written completely.
    static func twoPartServer(release: Signal, allSent: Signal = Signal()) async throws -> LoopbackServer {
        try await LoopbackServer.start { connection, _ in
            while await connection.readRequest() != nil {
                await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
                await connection.sendChunk(Data(firstPart))
                await release.hold()
                await connection.sendChunk(Data(secondPart))
                await connection.sendLastChunk()
                allSent.open()
            }
        }
    }

    @Test func bytesAreDeliveredBeforeTheResponseEnds() async throws {
        let release = Signal()
        let allSent = Signal()
        let server = try await Self.twoPartServer(release: release, allSent: allSent)
        let harness = try Harness(port: server.port)
        let queue = SynthesisEventQueue()
        harness.client.synthesize(harness.request(), to: queue)

        var received = Data()
        var terminal: SynthesisCompletion?
        while let event = try await queue.next() {
            switch event {
            case .responseStarted: break
            case .bytes(let data):
                received.append(data)
                if received.count == Self.firstPart.count {
                    // The first part is here while the server still holds the rest.
                    #expect(!allSent.isOpen)
                    #expect(terminal == nil)
                    release.open()
                }
            case .finished(let completion): terminal = completion
            }
        }
        #expect(received == Self.audio)
        #expect(try #require(terminal).outcome() == .complete)
    }

    @Test func aConsumerThatStopsListeningDoesNotCancelTheTransfer() async throws {
        let release = Signal()
        let allSent = Signal()
        let server = try await Self.twoPartServer(release: release, allSent: allSent)
        let harness = try Harness(port: server.port)
        let queue = SynthesisEventQueue()
        harness.client.synthesize(harness.request(), to: queue)

        // A listener that takes the first bytes and is then cancelled while it waits.
        let sawBytes = Signal()
        let listener = Task {
            var received = Data()
            while let event = try await queue.next() {
                if case .bytes(let data) = event {
                    received.append(data)
                    if received.count == Self.firstPart.count { sawBytes.open() }
                }
            }
            return received
        }
        await sawBytes.wait()
        listener.cancel()
        await #expect(throws: CancellationError.self) { try await listener.value }

        // Nobody listens. The transfer runs on all the same.
        release.open()
        await allSent.wait()
        let rest = try await Transcript(draining: queue)
        let completion = try rest.completion()
        #expect(rest.bytes == Self.secondPart)
        #expect(completion.report.urlErrorCode == nil)
        #expect(!completion.report.cancelledByUs)
        #expect(completion.report.bytesReceived == Self.audio.count)
        #expect(completion.outcome() == .complete)
        #expect(server.connectionCount == 1)
    }

    @Test func cancellingTheCallingTaskChangesNothing() async throws {
        let release = Signal()
        let server = try await Self.twoPartServer(release: release)
        let harness = try Harness(port: server.port)
        let queue = SynthesisEventQueue()
        let request = harness.request()
        let caller = Task {
            harness.client.synthesize(request, to: queue)
            try await Task.sleep(for: .seconds(60))
        }
        var events: [SynthesisEvent] = []
        while events.count < 2, let event = try await queue.next() { events.append(event) }
        caller.cancel()
        _ = await caller.result
        release.open()
        while let event = try await queue.next() { events.append(event) }

        guard case .finished(let completion) = events.last else {
            Issue.record("no terminal event")
            return
        }
        #expect(!completion.report.cancelledByUs)
        #expect(completion.report.bytesReceived == Self.audio.count)
        #expect(completion.outcome() == .complete)
    }

    @Test func aTransferOutlivesTheClientThatStartedIt() async throws {
        let release = Signal()
        let server = try await Self.twoPartServer(release: release)
        var harness: Harness? = try Harness(port: server.port)
        let queue = SynthesisEventQueue()
        if let harness { harness.client.synthesize(harness.request(), to: queue) }
        var events: [SynthesisEvent] = []
        while events.count < 2, let event = try await queue.next() { events.append(event) }

        // Nothing holds the client any more. Its sessions finish what is running.
        harness = nil
        release.open()
        while let event = try await queue.next() { events.append(event) }
        guard case .finished(let completion) = events.last else {
            Issue.record("no terminal event")
            return
        }
        #expect(completion.report.bytesReceived == Self.audio.count)
        #expect(completion.outcome() == .complete)
    }

    /// Records what the `SynthesisReceiver` contract promises about each call.
    final class RecordingReceiver: SynthesisReceiver {
        struct Call: Sendable {
            var event: SynthesisEvent
            var queueName: String?
            var overlapped: Bool
        }

        private struct State {
            var calls: [Call] = []
            var isInside = false
        }

        private let state = Mutex(State())
        let finished = Signal()

        var calls: [Call] { state.withLock { $0.calls } }

        func receive(_ event: SynthesisEvent) {
            let overlapped = state.withLock { state in
                defer { state.isInside = true }
                return state.isInside
            }
            // Long enough for a second call to run into this one, if one could.
            Thread.sleep(forTimeInterval: 0.002)
            state.withLock { state in
                state.calls.append(Call(event: event, queueName: OperationQueue.current?.name, overlapped: overlapped))
                state.isInside = false
            }
            if case .finished = event { finished.open() }
        }
    }

    static func expectContract(_ calls: [RecordingReceiver.Call], sourceLocation: SourceLocation = #_sourceLocation) {
        // On the provider's own queue, so never on the stack of the synthesize call.
        #expect(calls.allSatisfy { $0.queueName == "HereBook.AzureTTS.callbacks" }, sourceLocation: sourceLocation)
        #expect(calls.allSatisfy { !$0.overlapped }, sourceLocation: sourceLocation)
        let kinds = calls.map { call in
            switch call.event {
            case .responseStarted: "head"
            case .bytes: "bytes"
            case .finished: "finished"
            }
        }
        #expect(kinds.count { $0 == "finished" } == 1, sourceLocation: sourceLocation)
        #expect(kinds.last == "finished", sourceLocation: sourceLocation)
        #expect(kinds.count { $0 == "head" } <= 1, sourceLocation: sourceLocation)
        if let head = kinds.firstIndex(of: "head") { #expect(head == 0, sourceLocation: sourceLocation) }
    }

    @Test func aResponseReachesTheReceiverInOrderOnTheProvidersQueueAndTheReceiverIsLetGo() async throws {
        let release = Signal()
        release.open()
        let server = try await Self.twoPartServer(release: release)
        let harness = try Harness(port: server.port)

        var receiver: RecordingReceiver? = RecordingReceiver()
        weak let released = receiver
        let finished = try #require(receiver).finished
        harness.client.synthesize(harness.request(), to: try #require(receiver))
        await finished.wait()
        let calls = try #require(receiver).calls
        receiver = nil

        Self.expectContract(calls)
        #expect(calls.count >= 3)
        #expect(calls.reduce(into: Data()) { if case .bytes(let data) = $1.event { $0.append(data) } } == Self.audio)
        // Kept until `finished` was delivered, then let go.
        for _ in 0..<600 where released != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(released == nil)
    }

    @Test func aLocalFailureIsDeliveredLikeEveryOtherEnding() async throws {
        let server = try await LoopbackServer.start { connection, _ in connection.close() }
        let harness = try Harness(port: server.port, secrets: InMemorySecretStore())
        let receiver = RecordingReceiver()
        harness.client.synthesize(harness.request(), to: receiver)
        await receiver.finished.wait()

        Self.expectContract(receiver.calls)
        #expect(receiver.calls.count == 1)
    }

    /// PLAN 6.7 rule 5 is the gate's to decide, from when the caller got each event. What
    /// the completion says about time is on the same injected clock.
    @Test func theTimingIsOnTheInjectedClock() async throws {
        let sendHead = Signal()
        let release = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await sendHead.hold()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
            await connection.sendChunk(Data(Self.firstPart))
            await release.hold()
            await connection.sendLastChunk()
        }
        let clock = ManualTimeSource(start: 100)
        let harness = try Harness(port: server.port, clock: clock)
        let request = harness.request()
        let queue = SynthesisEventQueue()
        harness.client.synthesize(request, to: queue)

        #expect(await eventually { server.requests.count == 1 })
        clock.advance(by: 5)
        sendHead.open()
        var received = 0
        while received < Self.firstPart.count, let event = try await queue.next() {
            if case .bytes(let data) = event { received += data.count }
        }
        // Three seconds pass in which nothing arrives.
        clock.advance(by: 3)

        release.open()
        let completion = try await Transcript(draining: queue).completion()
        #expect(completion.timing == SynthesisTiming(startedAt: 100, responseStartedAt: 105, firstByteAt: 105, finishedAt: 108))
    }

    /// A cancel can cross the end of its request. Whether the request was cancelled is
    /// what URLSession says about the task, not that `cancel` was called.
    @Test func aCancelThatComesTooLateDoesNotMarkTheRequestCancelled() async throws {
        let harness = try Harness(port: 9)
        let url = try #require(URL(string: "https://westus.tts.speech.microsoft.com/cognitiveservices/v1"))
        let head = try #require(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "audio/mpeg"]))
        func completion(endingWith error: URLError?) async throws -> SynthesisCompletion {
            let queue = SynthesisEventQueue()
            let transfer = SynthesisTransfer(
                request: harness.request(), receiver: queue, startedAt: 0, clock: SystemTimeSource(), onEnd: {})
            transfer.responseArrived(head)
            transfer.cancel()
            transfer.completed(error: error)
            return try await Transcript(draining: queue).completion()
        }

        let finishedFirst = try await completion(endingWith: nil)
        #expect(!finishedFirst.report.cancelledByUs)
        #expect(finishedFirst.outcome() == .complete)
        let failedFirst = try await completion(endingWith: URLError(.timedOut))
        #expect(!failedFirst.report.cancelledByUs)
        let cancelled = try await completion(endingWith: URLError(.cancelled))
        #expect(cancelled.report.cancelledByUs)
        #expect(cancelled.outcome() == .startedThenDropped)
    }

    @Test func cancellingAnUnknownOrFinishedRequestDoesNothing() async throws {
        let release = Signal()
        release.open()
        let server = try await Self.twoPartServer(release: release)
        let harness = try Harness(port: server.port)
        let first = harness.request()
        harness.client.cancel(first.id)
        #expect(try await harness.run(first).completion().outcome() == .complete)
        harness.client.cancel(first.id)
        #expect(try await harness.run(harness.request()).completion().outcome() == .complete)
    }
}
