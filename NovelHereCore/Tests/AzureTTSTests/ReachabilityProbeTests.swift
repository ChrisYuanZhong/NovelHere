import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// The keyless reachability check (PLAN 6.7 rule 2) against the loopback server.
@Suite(.timeLimit(.minutes(1)))
struct ReachabilityProbeTests {
    /// Answers every request with `status` and no body.
    static func server(answering status: Int, after delay: Duration = .zero) async throws -> LoopbackServer {
        try await LoopbackServer.start { connection, _ in
            while await connection.readRequest() != nil {
                try? await Task.sleep(for: delay)
                await connection.send(responseHead(status, ["Content-Length: 0"]))
            }
        }
    }

    @Test func theCheckIsAKeylessGetAndMeasuresTheRoundTrip() async throws {
        let server = try await Self.server(answering: 401, after: .milliseconds(60))
        let harness = try Harness(port: server.port)
        let result = await harness.client.probe(harness.checkRequest)

        guard case .answered(status: 401, let roundTrip) = result.check else {
            Issue.record("not answered: \(result)")
            return
        }
        // Request start to response start, from the task's metrics.
        #expect(roundTrip >= 0.05)
        #expect(roundTrip < 5)
        #expect(result.urlErrorCode == nil)
        #expect(ReachabilityCheck.verdict(for: result.check) == .passed(roundTripSeconds: roundTrip))

        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "GET")
        #expect(request.path == "/cognitiveservices/voices/list")
        #expect(request.headers["ocp-apim-subscription-key"] == nil)
        #expect(request.headers["cookie"] == nil)
        #expect(request.headers["authorization"] == nil)
        #expect(request.headers["user-agent"] == "NovelHere")
        #expect(request.declaredBodyLength == 0)
        #expect(!request.headers.values.contains { $0.contains(Fake.key) })
    }

    @Test(arguments: [(429, CheckVerdict.failed), (503, .serverTrouble)])
    func anyStatusIsAnAnswer(status: Int, verdict: CheckVerdict) async throws {
        let server = try await Self.server(answering: status)
        let harness = try Harness(port: server.port)
        let result = await harness.client.probe(harness.checkRequest)

        guard case .answered(status: status, _) = result.check else {
            Issue.record("not answered: \(result)")
            return
        }
        #expect(ReachabilityCheck.verdict(for: result.check) == verdict)
    }

    @Test func aRefusedConnectionIsNoAnswer() async throws {
        let harness = try Harness(port: try await LoopbackServer.closedPort())
        let result = await harness.client.probe(harness.checkRequest)
        #expect(result == .failed(urlErrorCode: URLError.Code.cannotConnectToHost.rawValue))
        #expect(result.check == .noAnswer)
    }

    @Test func aCheckEndsAtItsDeadlineAndLeavesItsSessionUsable() async throws {
        let server = try await LoopbackServer.start { connection, index in
            guard await connection.readRequest() != nil, index > 0 else { return }
            await connection.send(responseHead(401, ["Content-Length: 0"]))
        }
        let harness = try Harness(port: server.port)
        var request = harness.checkRequest
        request.connectTimeoutSeconds = 0.3
        request.answerTimeoutSeconds = 0.2

        let clock = ContinuousClock()
        let started = clock.now
        let result = await harness.client.probe(request)
        let elapsed = clock.now - started
        #expect(result == .failed(urlErrorCode: URLError.Code.timedOut.rawValue))
        #expect(result.check == .noAnswer)
        #expect(elapsed >= .milliseconds(450))
        #expect(elapsed < .seconds(3))

        // The same session takes the next check: a timed-out check retires nothing.
        let second = await harness.client.probe(harness.checkRequest)
        guard case .answered(status: 401, _) = second.check else {
            Issue.record("not answered: \(second)")
            return
        }
    }

    /// A body that trickles in keeps URLSession's idle timeout from ever firing: only the
    /// check's own timer ends it, and a check that ran into its deadline is a failed one.
    @Test func aTricklingAnswerEndsAtTheDeadlineToo() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(401, ["Content-Length: 60"]))
            for _ in 0..<60 {
                await connection.send(".")
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let harness = try Harness(port: server.port)
        var request = harness.checkRequest
        request.connectTimeoutSeconds = 0.4
        request.answerTimeoutSeconds = 0.4

        let clock = ContinuousClock()
        let started = clock.now
        let result = await harness.client.probe(request)
        let elapsed = clock.now - started
        #expect(result == .failed(urlErrorCode: URLError.Code.timedOut.rawValue))
        #expect(elapsed >= .milliseconds(750))
        #expect(elapsed < .seconds(3))
    }

    /// A status that arrived in time is an answer, also when the body is still trickling
    /// in at the deadline: rule 2 passes on the status, and the body is of no interest.
    /// (The type is stated: without one URLSession holds the response back to sniff it.)
    @Test func aStatusBeforeTheDeadlineIsAnAnswerThoughItsBodyOutlastsIt() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await connection.send(responseHead(401, ["Content-Type: application/json", "Content-Length: 60"]))
            for _ in 0..<60 {
                await connection.send(" ")
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let harness = try Harness(port: server.port)
        var request = harness.checkRequest
        request.connectTimeoutSeconds = 0.4
        request.answerTimeoutSeconds = 0.4

        let clock = ContinuousClock()
        let started = clock.now
        let result = await harness.client.probe(request)
        let elapsed = clock.now - started
        guard case .answered(status: 401, _) = result.check else {
            Issue.record("not answered: \(result)")
            return
        }
        #expect(elapsed < .seconds(3))
    }

    @Test func cancelingTheCallingTaskEndsTheCheckAsCanceled() async throws {
        let received = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            received.open()
        }
        let harness = try Harness(port: server.port)
        let request = harness.checkRequest
        let check = Task { await harness.client.probe(request) }
        await received.wait()
        check.cancel()
        let result = await check.value

        #expect(result == .failed(urlErrorCode: URLError.Code.cancelled.rawValue))
        #expect(result.check == .noAnswer)
    }

    @Test func aCheckOfACanceledTaskIsNotRun() async throws {
        let server = try await Self.server(answering: 401)
        let harness = try Harness(port: server.port)
        let request = harness.checkRequest
        let check = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await harness.client.probe(request)
        }
        #expect(await check.value == .failed(urlErrorCode: URLError.Code.cancelled.rawValue))
        #expect(server.connectionCount == 0)
    }

    @Test func aHostThatIsNotAzuresIsRefusedWithoutARequest() async throws {
        let server = try await Self.server(answering: 401)
        let harness = try Harness(port: server.port)
        let result = await harness.client.probe(ProbeRequest(session: SessionKey(host: HostKey("tts.example.com"), generation: 1)))

        #expect(result == .failed(urlErrorCode: URLError.Code.badURL.rawValue))
        #expect(result.check == .refusedByPolicy)
        #expect(server.connectionCount == 0)
    }

    /// With a URL cache the second answer would come from it, and the metrics would gain a
    /// lookup transaction that looks like a send.
    @Test func nothingIsAnsweredFromACache() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            while await connection.readRequest() != nil {
                await connection.send(responseHead(200, [
                    "Content-Type: application/json", "Cache-Control: public, max-age=3600", #"ETag: "v1""#, "Content-Length: 2",
                ]) + "[]")
            }
        }
        let harness = try Harness(port: server.port)
        for _ in 0..<2 {
            let result = await harness.client.probe(harness.checkRequest)
            guard case .answered(status: 200, _) = result.check else {
                Issue.record("not answered: \(result)")
                return
            }
        }

        #expect(server.requests.count == 2)
        #expect(harness.transactions.count == 2)
        for transactions in harness.transactions {
            #expect(transactions.count == 1)
            #expect(transactions.allSatisfy { $0.isNetworkLoad && $0.requestStarted && $0.requestEnded })
        }
    }
}
