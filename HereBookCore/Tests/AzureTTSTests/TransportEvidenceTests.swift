import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// Each way a text request can end, produced for real against the loopback server, and what
/// it is worth by PLAN 6.7 "What an attempt costs": the evidence comes from URLSession's own
/// metrics, the verdict from `AttemptClassifier`.
@Suite(.timeLimit(.minutes(1)))
struct TransportEvidenceTests {
    @Test func aRefusedConnectionWasNeverSent() async throws {
        let harness = try Harness(port: try await LoopbackServer.closedPort())
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        #expect(transcript.events.count == 1)
        #expect(completion.report.urlErrorCode == URLError.Code.cannotConnectToHost.rawValue)
        #expect(!completion.report.requestStarted)
        #expect(!completion.report.bodyFullySent)
        #expect(completion.report.httpStatus == nil)
        #expect(completion.outcome() == .neverSent(.connection))
        let cost = AttemptClassifier.cost(of: completion.outcome())
        #expect(cost.characters == .none)
        #expect(cost.refundsLimiterSlot)
    }

    /// The server hangs up without reading. A small body is in the socket buffer by then,
    /// and the client cannot know what became of it: possibly sent, and never sent twice.
    @Test func aConnectionClosedBeforeReadingIsPossiblySentAndNotSentAgain() async throws {
        let server = try await LoopbackServer.start { connection, _ in connection.close() }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        #expect(transcript.events.count == 1)
        #expect(completion.report.urlErrorCode == URLError.Code.networkConnectionLost.rawValue)
        #expect(completion.report.requestStarted)
        #expect(completion.report.httpStatus == nil)
        #expect(!completion.report.canceledByUs)
        #expect(completion.outcome() == (completion.report.bodyFullySent ? .possiblySent : .notFullySent))
        #expect(!AttemptClassifier.cost(of: completion.outcome()).refundsLimiterSlot)
        #expect(server.connectionCount == 1)
        #expect(harness.transactions.allSatisfy { !TransportEvidence.wasResent($0) })
    }

    /// Far more than the socket buffers of both ends hold, so the body cannot have left.
    static let hugeText = String(repeating: "word ", count: 3_000_000)

    @Test func aBodyThatStopsHalfwayIsNotFullySent() async throws {
        let hold = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            guard await connection.readHead() != nil else { return }
            _ = await connection.readBody(upTo: 100_000)
            await hold.hold()
            connection.close()
        }
        defer { hold.open() }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request(text: Self.hugeText, idleSeconds: 1))
        let completion = try transcript.completion()

        #expect(transcript.events.count == 1)
        #expect(completion.report.urlErrorCode == URLError.Code.timedOut.rawValue)
        #expect(completion.report.requestStarted)
        #expect(!completion.report.bodyFullySent)
        #expect(completion.report.httpStatus == nil)
        #expect(completion.outcome() == .notFullySent)
        let cost = AttemptClassifier.cost(of: completion.outcome())
        #expect(cost.characters == .none)
        #expect(!cost.refundsLimiterSlot)
        #expect(server.connectionCount == 1)
    }

    /// The server reads part of the body and hangs up. Measured: URLSession then reports
    /// the request as ended in about half the runs although most of the body never left,
    /// so the verdict is "not fully sent" or, on the costly side, "possibly sent". It is
    /// never "never sent", and the request is not sent again.
    @Test func aBodyCutByAResetIsNeverCalledUnsentAndNotSentAgain() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            guard await connection.readHead() != nil else { return }
            _ = await connection.readBody(upTo: 100_000)
            connection.close()
        }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request(text: Self.hugeText))
        let completion = try transcript.completion()

        #expect(transcript.events.count == 1)
        #expect(completion.report.urlErrorCode == URLError.Code.networkConnectionLost.rawValue)
        #expect(completion.report.requestStarted)
        #expect(completion.report.httpStatus == nil)
        #expect(completion.outcome() == (completion.report.bodyFullySent ? .possiblySent : .notFullySent))
        #expect(!AttemptClassifier.cost(of: completion.outcome()).refundsLimiterSlot)
        #expect(server.connectionCount == 1)
        #expect(harness.transactions.allSatisfy { !TransportEvidence.wasResent($0) })
    }

    @Test func aBodySentAndNeverAnsweredIsPossiblySentAfterTheIdleTimeout() async throws {
        let hold = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await hold.hold()
            connection.close()
        }
        defer { hold.open() }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request(idleSeconds: 1))
        let completion = try transcript.completion()

        #expect(transcript.events.count == 1)
        #expect(completion.report.urlErrorCode == URLError.Code.timedOut.rawValue)
        #expect(completion.report.requestStarted)
        #expect(completion.report.bodyFullySent)
        #expect(completion.report.httpStatus == nil)
        #expect(!completion.report.canceledByUs)
        #expect(completion.outcome() == .possiblySent)
        let cost = AttemptClassifier.cost(of: completion.outcome())
        #expect(cost.characters == .wholeRequestLost)
        #expect(!cost.refundsLimiterSlot)
        #expect(server.requests.count == 1)
        #expect(server.connectionCount == 1)
    }

    @Test func aBodySentAndThenCanceledIsPossiblySentAndCanceledByUs() async throws {
        let received = Signal()
        let hold = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            received.open()
            await hold.hold()
            connection.close()
        }
        defer { hold.open() }
        let harness = try Harness(port: server.port)
        let request = harness.request()
        let queue = SynthesisEventQueue()
        harness.client.synthesize(request, to: queue)
        await received.wait()
        harness.client.cancel(request.id)
        let completion = try await Transcript(draining: queue).completion()

        #expect(completion.report.urlErrorCode == URLError.Code.cancelled.rawValue)
        #expect(completion.report.canceledByUs)
        #expect(completion.report.bodyFullySent)
        #expect(completion.outcome() == .possiblySent)
    }

    @Test(arguments: [
        (401, [String](), nil as TimeInterval?),
        (429, [], nil),
        (429, ["Retry-After: 37"], 37),
        (503, [], nil),
        (503, ["Retry-After: 120"], 120),
    ])
    func anErrorStatusCostsNoCharacters(status: Int, headers: [String], retryAfter: TimeInterval?) async throws {
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(status, headers + ["Content-Type: application/json", "Content-Length: 22"]))
            await connection.send(#"{"error":"not today."}"#)
        }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        // The head, then the end: an error body is never forwarded.
        #expect(transcript.events.count == 2)
        #expect(transcript.heads == [ResponseHead(status: status, contentType: "application/json", retryAfterSeconds: retryAfter)])
        #expect(completion.report.urlErrorCode == nil)
        #expect(completion.report.httpStatus == status)
        #expect(completion.report.bytesReceived == 22)
        #expect(completion.hints == ServerHints(retryAfter: retryAfter))
        #expect(completion.outcome() == .httpStatus(status))
        let cost = AttemptClassifier.cost(of: completion.outcome())
        #expect(cost.characters == .none)
        #expect(!cost.refundsLimiterSlot)
    }

    @Test func aQuotaAnswerCarriesItsHints() async throws {
        let body = #"{"error":{"code":"429","message":"Out of call volume quota. Quota will be replenished in 1.02:03:04."}}"#
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(429, ["Content-Length: \(body.utf8.count)"]) + body)
        }
        let harness = try Harness(port: server.port)
        let completion = try await harness.run(harness.request()).completion()

        #expect(completion.hints == ServerHints(retryAfter: nil, bodyMentionsQuota: true, replenishAfter: 93_784))
        #expect(completion.outcome() == .httpStatus(429))
    }

    @Test func aCompleteAnswerIsCompleteAndItsBytesArriveInOrder() async throws {
        let audio = Fake.audio(30_000)
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
            for start in stride(from: 0, to: audio.count, by: 7_200) {
                await connection.sendChunk(audio.subdata(in: start..<min(start + 7_200, audio.count)))
                try? await Task.sleep(for: .milliseconds(20))
            }
            await connection.sendLastChunk()
        }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        guard case .responseStarted(let head) = transcript.events.first else {
            Issue.record("the first event is not the head")
            return
        }
        #expect(head == ResponseHead(status: 200, contentType: "audio/mpeg"))
        #expect(transcript.heads.count == 1)
        #expect(transcript.bytes == audio)
        #expect(transcript.chunkCount > 1)
        #expect(completion.report == AttemptReport(
            requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: audio.count))
        #expect(completion.hints == .none)
        #expect(completion.localFailure == nil)
        #expect(!completion.responseIsNotAudio)
        #expect(completion.outcome() == .complete)
        #expect(completion.outcome(audio: .noFrames) == .invalidAudio)
        #expect(AttemptClassifier.cost(of: completion.outcome()).characters == .used)
        // Chunked on HTTP/1.1, the way the service sends its audio on HTTP/1.1.
        #expect(completion.bodyFraming == .chunked)
        #expect(completion.networkProtocol == .http1)
        #expect(!completion.reusedConnection)
        #expect(!completion.wasResent)

        let timing = completion.timing
        let responseStartedAt = try #require(timing.responseStartedAt)
        let firstByteAt = try #require(timing.firstByteAt)
        #expect(timing.startedAt <= responseStartedAt)
        #expect(responseStartedAt <= firstByteAt)
        #expect(firstByteAt < timing.finishedAt)

        // The facts are URLSession's own: one transaction, a network load, sent and answered.
        let transactions = try #require(harness.transactions.first)
        #expect(transactions.count == 1)
        let facts = try #require(transactions.first)
        #expect(facts.isNetworkLoad)
        #expect(facts.requestStarted)
        #expect(facts.requestEnded)
        #expect(try #require(facts.roundTripSeconds) >= 0)
        #expect(facts.networkProtocol == .http1)
        #expect(!facts.reusedConnection)
        #expect(server.requests.count == 1)
    }

    /// With a `Content-Length`, URLSession reports a body that stops short as an error
    /// (the next test), so a 200 that ended without one is whole as far as the transport
    /// goes.
    @Test func anAnswerWithALengthHasAVerifiedEnd() async throws {
        let audio = Fake.audio(2_880)
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Content-Length: \(audio.count)"]))
            await connection.send(audio)
        }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        #expect(transcript.bytes == audio)
        #expect(completion.report.urlErrorCode == nil)
        #expect(completion.networkProtocol == .http1)
        #expect(completion.bodyFraming == .contentLength)
        #expect(completion.outcome() == .complete)
    }

    @Test func anAnswerDroppedAfterSomeBytesIsStartedThenDropped() async throws {
        let audio = Fake.audio(4_000)
        let delivered = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Content-Length: 10000"]))
            await connection.send(audio)
            // URLSession may drop bytes it has not handed on yet when the connection dies.
            await delivered.hold()
            connection.close()
        }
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
                if received.count == audio.count { delivered.open() }
            case .finished(let completion): terminal = completion
            }
        }
        let completion = try #require(terminal)

        #expect(received == audio)
        #expect(completion.report.urlErrorCode == URLError.Code.networkConnectionLost.rawValue)
        #expect(completion.report.httpStatus == 200)
        #expect(completion.report.bytesReceived == 4_000)
        #expect(!completion.report.canceledByUs)
        #expect(completion.outcome() == .startedThenDropped)
        let cost = AttemptClassifier.cost(of: completion.outcome())
        #expect(cost.characters == .wholeRequestLost)
        #expect(server.requests.count == 1)
        #expect(completion.bodyFraming == .contentLength)
    }

    /// The idle second runs from the last bytes, which the server sends half a second in.
    @Test func anAnswerThatStallsEndsAtTheIdleTimeout() async throws {
        let audio = Fake.audio(2_880)
        let hold = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
            try? await Task.sleep(for: .milliseconds(500))
            await connection.sendChunk(audio)
            await hold.hold()
            connection.close()
        }
        defer { hold.open() }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request(idleSeconds: 1))
        let completion = try transcript.completion()

        #expect(transcript.bytes == audio)
        #expect(completion.report.urlErrorCode == URLError.Code.timedOut.rawValue)
        #expect(completion.report.httpStatus == 200)
        #expect(completion.outcome() == .startedThenDropped)
        // Idle, not total: a limit on the whole request would have ended it after 1 s.
        #expect(completion.timing.totalSeconds >= 1.3)
        #expect(try #require(completion.timing.firstByteSeconds) >= 0.45)
    }

    /// PLAN 6.7 rule 5: "A response that is still delivering bytes is never aborted. Idle
    /// timeout is 10 s with no fixed total timeout." The answer takes twice the idle time
    /// and never pauses for as long as it.
    @Test func anAnswerThatKeepsDeliveringOutlastsTheIdleTimeout() async throws {
        let audio = Fake.audio(7 * 720)
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
            for start in stride(from: 0, to: audio.count, by: 720) {
                try? await Task.sleep(for: .milliseconds(300))
                await connection.sendChunk(audio.subdata(in: start..<start + 720))
            }
            await connection.sendLastChunk()
        }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request(idleSeconds: 1))
        let completion = try transcript.completion()

        #expect(transcript.bytes == audio)
        #expect(completion.report.urlErrorCode == nil)
        #expect(completion.outcome() == .complete)
        #expect(completion.timing.totalSeconds >= 1.8)
    }

    /// Decision 81: whether an answer is whole is the transfer's end. What URLSession reports
    /// when an HTTP/1.1 answer ends early, each way (docs/cloud-audio-checks.md, "What the
    /// connection reports"; HTTP/2 was measured with a TLS server outside the repository):
    /// every failure of the connection is an error, a reset included, and so is a close in
    /// the middle of a chunk or before the length. Two endings are reported clean: a close
    /// between two chunks, which only the sender makes, and anything that ends a body framed
    /// by the close of the connection, a reset included. A reset is made here by closing
    /// with the request's body unread.
    @Test(arguments: EarlyEnd.allCases)
    func whatTheTransportReportsWhenAnAnswerEndsEarly(_ ending: EarlyEnd) async throws {
        let audio = Fake.audio(8_000)
        let delivered = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            if ending.resets {
                guard await connection.readHead() != nil else { return }
            } else {
                _ = await connection.readRequest()
            }
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg"] + ending.framingHeaders(total: 20_000)))
            await connection.send(ending.framed(audio))
            await delivered.hold()
            connection.close()
        }
        let harness = try Harness(port: server.port)
        let queue = SynthesisEventQueue()
        harness.client.synthesize(harness.request(), to: queue)
        var received = 0
        var terminal: SynthesisCompletion?
        while let event = try await queue.next() {
            switch event {
            case .responseStarted: break
            case .bytes(let data):
                received += data.count
                if received >= ending.deliveredBytes(of: audio) { delivered.open() }
            case .finished(let completion): terminal = completion
            }
        }
        let completion = try #require(terminal)

        #expect(completion.report.httpStatus == 200)
        #expect(completion.networkProtocol == .http1)
        #expect(completion.bodyFraming == ending.bodyFraming)
        #expect(completion.report.urlErrorCode == ending.expectedError)
        #expect(completion.outcome() == (ending.expectedError == nil ? .complete : .startedThenDropped))
    }

    @Test func cancelingAnArrivingAnswerIsStartedThenDroppedAndCanceledByUs() async throws {
        let audio = Fake.audio(2_880)
        let hold = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
            await connection.sendChunk(audio)
            await hold.hold()
            connection.close()
        }
        defer { hold.open() }
        let harness = try Harness(port: server.port)
        let request = harness.request()
        let queue = SynthesisEventQueue()
        harness.client.synthesize(request, to: queue)
        var events: [SynthesisEvent] = []
        while let event = try await queue.next() {
            events.append(event)
            if case .bytes = event { harness.client.cancel(request.id) }
        }
        guard case .finished(let completion) = events.last else {
            Issue.record("no terminal event")
            return
        }
        #expect(completion.report.canceledByUs)
        #expect(completion.report.urlErrorCode == URLError.Code.cancelled.rawValue)
        #expect(completion.report.bytesReceived == audio.count)
        #expect(completion.outcome() == .startedThenDropped)
    }

    /// A portal or a proxy answering in the service's place: nothing is forwarded, nothing
    /// is counted, and it is not `invalidAudio` (the format check does not count for it).
    @Test func aSuccessThatIsNotAudioIsForwardedToNobody() async throws {
        let page = "<html><body>Please sign in to the network.</body></html>"
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            // Without a length, as the service's own answers.
            await connection.send(responseHead(200, ["Content-Type: text/html; charset=utf-8", "Transfer-Encoding: chunked"]))
            await connection.sendChunk(Data(page.utf8))
            await connection.sendLastChunk()
        }
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        #expect(transcript.events.count == 2)
        #expect(transcript.heads == [ResponseHead(status: 200, contentType: "text/html")])
        #expect(transcript.heads.first?.isAudio == false)
        #expect(transcript.bytes.isEmpty)
        #expect(completion.responseIsNotAudio)
        #expect(completion.report.urlErrorCode == nil)
        #expect(completion.report.bytesReceived == page.utf8.count)
        #expect(completion.outcome() == .neverSent(.intercepted))
        #expect(completion.outcome(audio: .noFrames) == .neverSent(.intercepted))
        #expect(completion.bodyFraming == .chunked)
    }

    @Test func aRedirectIsNotFollowed() async throws {
        let elsewhere = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Content-Length: 0"]))
        }
        let elsewherePort = elsewhere.port
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(307, ["Location: http://127.0.0.1:\(elsewherePort)/cognitiveservices/v1", "Content-Length: 0"]))
        }
        let harness = try Harness(port: server.port)
        let completion = try await harness.run(harness.request()).completion()

        #expect(completion.outcome() == .httpStatus(307))
        #expect(server.requests.count == 1)
        #expect(elsewhere.connectionCount == 0)
    }
}

/// One way an HTTP/1.1 answer of 20,000 bytes ends after 8,000 of them, and what URLSession
/// reports for it (measured on loopback; decision 81).
enum EarlyEnd: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Two whole chunks, then the connection is closed: no last chunk. Only a sender (the
    /// server or a proxy that gave up) ends a body so. Reported clean.
    case closeBetweenChunks
    /// The second chunk is cut in its middle, then closed.
    case closeInsideAChunk
    /// A chunk's size line is cut, then closed: the framing cannot be read.
    case closeInsideASizeLine
    /// Two whole chunks, then the connection is reset.
    case resetBetweenChunks
    /// 8,000 of a `Content-Length` of 20,000, then closed.
    case closeBeforeTheLength
    /// 8,000 of a `Content-Length` of 20,000, then reset.
    case resetBeforeTheLength
    /// No length, not chunked: the close is the end. Reported clean.
    case closeWithoutFraming
    /// No length, not chunked, and the connection is reset: reported clean all the same.
    case resetWithoutFraming

    var testDescription: String { rawValue }

    var resets: Bool { [.resetBetweenChunks, .resetBeforeTheLength, .resetWithoutFraming].contains(self) }

    var bodyFraming: BodyFraming {
        switch self {
        case .closeBetweenChunks, .closeInsideAChunk, .closeInsideASizeLine, .resetBetweenChunks: .chunked
        case .closeBeforeTheLength, .resetBeforeTheLength: .contentLength
        case .closeWithoutFraming, .resetWithoutFraming: .connectionClose
        }
    }

    /// `URLError.Code` raw value; nil: the task ends without an error.
    var expectedError: Int? {
        switch self {
        case .closeBetweenChunks, .closeWithoutFraming, .resetWithoutFraming: nil
        case .closeInsideASizeLine: URLError.Code.cannotParseResponse.rawValue
        case .closeInsideAChunk, .resetBetweenChunks, .closeBeforeTheLength, .resetBeforeTheLength:
            URLError.Code.networkConnectionLost.rawValue
        }
    }

    func framingHeaders(total: Int) -> [String] {
        switch bodyFraming {
        case .chunked: ["Transfer-Encoding: chunked"]
        case .contentLength: ["Content-Length: \(total)"]
        case .connectionClose, .streamFrames: ["Connection: close"]
        }
    }

    /// The bytes on the wire for `audio` (8,000 bytes).
    func framed(_ audio: Data) -> Data {
        func chunk(_ data: Data, declared: Int? = nil) -> Data {
            Data("\(String(declared ?? data.count, radix: 16))\r\n".utf8) + data + Data("\r\n".utf8)
        }
        let first = audio.prefix(4_000), second = audio.suffix(4_000)
        switch self {
        case .closeBetweenChunks, .resetBetweenChunks:
            return chunk(first) + chunk(second)
        case .closeInsideAChunk:
            // The second chunk says 8,000 and brings 4,000.
            return chunk(first) + Data("\(String(8_000, radix: 16))\r\n".utf8) + second
        case .closeInsideASizeLine:
            return chunk(first) + chunk(second) + Data("fa".utf8)
        case .closeBeforeTheLength, .resetBeforeTheLength, .closeWithoutFraming, .resetWithoutFraming:
            return audio
        }
    }

    /// Body bytes the client has before the connection ends.
    func deliveredBytes(of audio: Data) -> Int { audio.count }
}
