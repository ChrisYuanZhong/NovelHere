import Foundation
import ListeningContracts
import Testing
import TTSControl
@testable import AzureTTS

/// Headers and error bodies. No network: the responses are built by hand, which is all a
/// stub is good for here (it yields no transaction metrics).
@Suite struct ResponseParsingTests {
    static func response(_ status: Int, _ headers: [String: String]) throws -> HTTPURLResponse {
        let url = try #require(URL(string: "https://westus.tts.speech.microsoft.com/cognitiveservices/v1"))
        return try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
    }

    @Test func theHeadCarriesStatusMediaTypeAndRetryAfter() throws {
        let head = ResponseHeadParser.head(of: try Self.response(429, ["Content-Type": "Application/JSON; charset=utf-8", "Retry-After": "12"]))
        #expect(head == ResponseHead(status: 429, contentType: "application/json", retryAfterSeconds: 12))
        #expect(!head.isAudio)

        let audio = ResponseHeadParser.head(of: try Self.response(200, ["content-type": "audio/mpeg"]))
        #expect(audio == ResponseHead(status: 200, contentType: "audio/mpeg"))
        #expect(audio.isAudio)

        let bare = ResponseHeadParser.head(of: try Self.response(400, [:]))
        #expect(bare == ResponseHead(status: 400))
    }

    /// SiliconFlow's "application/audio" (decision 124), as a server would send it: read
    /// from the header, it is audio; a JSON or HTML answer is not.
    @Test func applicationAudioFromTheHeaderIsAudio() throws {
        let siliconFlow = ResponseHeadParser.head(of: try Self.response(200, ["Content-Type": "Application/Audio; charset=binary"]))
        #expect(siliconFlow == ResponseHead(status: 200, contentType: "application/audio"))
        #expect(siliconFlow.isAudio)
        for type in ["application/json; charset=utf-8", "text/html; charset=UTF-8"] {
            #expect(!ResponseHeadParser.head(of: try Self.response(200, ["Content-Type": type])).isAudio, "\(type)")
        }
    }

    @Test(arguments: [
        ("audio/mpeg", "audio/mpeg"), (" Audio/MPEG ; codecs=mp3", "audio/mpeg"), ("", nil), ("  ;x=1", nil),
    ] as [(String, String?)])
    func mediaTypesAreLowercasedWithoutParameters(header: String, expected: String?) {
        #expect(ResponseHeadParser.mediaType(header) == expected)
    }

    @Test func retryAfterInSecondsIsTakenAsIs() {
        #expect(ResponseHeadParser.retryAfterSeconds("30", date: nil) == 30)
        #expect(ResponseHeadParser.retryAfterSeconds(" 2.5 ", date: nil) == 2.5)
        #expect(ResponseHeadParser.retryAfterSeconds("0", date: nil) == 0)
        #expect(ResponseHeadParser.retryAfterSeconds("-5", date: nil) == nil)
        #expect(ResponseHeadParser.retryAfterSeconds("nan", date: nil) == nil)
        #expect(ResponseHeadParser.retryAfterSeconds("soon", date: nil) == nil)
        #expect(ResponseHeadParser.retryAfterSeconds("", date: nil) == nil)
        #expect(ResponseHeadParser.retryAfterSeconds(nil, date: nil) == nil)
    }

    /// A dated value is measured against the response's own `Date`, never a local clock.
    @Test func aDatedRetryAfterIsMeasuredAgainstTheResponsesDate() {
        let sentAt = "Sat, 28 Nov 2026 10:00:00 GMT"
        #expect(ResponseHeadParser.retryAfterSeconds("Sat, 28 Nov 2026 10:01:30 GMT", date: sentAt) == 90)
        #expect(ResponseHeadParser.retryAfterSeconds("Saturday, 28-Nov-26 10:00:45 GMT", date: sentAt) == 45)
        #expect(ResponseHeadParser.retryAfterSeconds("Sat Nov 28 10:00:20 2026", date: sentAt) == 20)
        // Already past: no wait.
        #expect(ResponseHeadParser.retryAfterSeconds("Sat, 28 Nov 2026 09:59:00 GMT", date: sentAt) == 0)
        // Without a `Date` header there is nothing to measure against.
        #expect(ResponseHeadParser.retryAfterSeconds("Sat, 28 Nov 2026 10:01:30 GMT", date: nil) == nil)
        #expect(ResponseHeadParser.retryAfterSeconds("Sat, 28 Nov 2026 10:01:30 GMT", date: "yesterday") == nil)
    }

    @Test func anEmptyErrorBodyGivesNoHints() {
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: Data()) == .none)
        #expect(ServerHintParser.hints(retryAfterSeconds: 9, body: Data()) == ServerHints(retryAfter: 9))
    }

    @Test func aBodyCanStateAWaitAndMentionQuota() {
        let rate = Data(#"{"error":{"code":"429","message":"Rate limit is exceeded. Try again in 26 seconds."}}"#.utf8)
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: rate) == ServerHints(retryAfter: 26))
        // The header wins over the body.
        #expect(ServerHintParser.hints(retryAfterSeconds: 40, body: rate) == ServerHints(retryAfter: 40))

        let minutes = Data("Too many requests, retry after 2 minutes".utf8)
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: minutes) == ServerHints(retryAfter: 120))

        // OpenAI's short forms.
        #expect(ServerHintParser.statedWait(in: "rate limit reached for tts-1. please try again in 20s.") == 20)
        #expect(ServerHintParser.statedWait(in: "please try again in 1.5s") == 1.5)
        #expect(ServerHintParser.statedWait(in: "please try again in 120ms.") == 0.12)
        #expect(ServerHintParser.statedWait(in: "try again in 2m") == 120)
        #expect(ServerHintParser.statedWait(in: "try again in 5 more minutes") == nil)
        #expect(ServerHintParser.statedWait(in: "try again in 1m30s") == 90)
        #expect(ServerHintParser.statedWait(in: "please try again in 6m0s.") == 360)
        #expect(ServerHintParser.statedWait(in: "try again in 1h2m3s") == 3_723)
        #expect(ServerHintParser.statedWait(in: "try again in 26 seconds") == 26)

        let quota = Data("Out of call volume QUOTA. Quota will be replenished in 03:04:05.".utf8)
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: quota)
            == ServerHints(bodyMentionsQuota: true, replenishAfter: 11_045))

        let days = Data("Quota will be replenished in 2.00:00:10.".utf8)
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: days)
            == ServerHints(bodyMentionsQuota: true, replenishAfter: 172_810))
    }

    @Test func onlyTheStartOfALongBodyIsRead() {
        let padding = String(repeating: " ", count: ServerHintParser.bodyLimit)
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: Data((padding + "quota").utf8)) == .none)
        #expect(ServerHintParser.hints(retryAfterSeconds: nil, body: Data(("quota" + padding).utf8)).bodyMentionsQuota)
    }

    @Test func errorCodesAndRefusalReasonsAreReadFromTheError() {
        #expect(TransportFailure.urlErrorCode(of: nil) == nil)
        #expect(TransportFailure.urlErrorCode(of: URLError(.timedOut)) == -1001)
        #expect(TransportFailure.urlErrorCode(of: CocoaError(.fileNoSuchFile)) == -1)

        #expect(TransportFailure.unavailableReason(of: URLError(.notConnectedToInternet)) == nil)
        let reasons: [(URLError.NetworkUnavailableReason, NetworkUnavailableReason)] = [
            (.cellular, .requestForbidsCellular), (.expensive, .requestForbidsExpensive),
            (.constrained, .requestForbidsConstrained),
        ] + ultraConstrainedReason
        for (system, expected) in reasons {
            let error = URLError(.notConnectedToInternet, userInfo: [NSURLErrorNetworkUnavailableReasonKey: system.rawValue])
            #expect(TransportFailure.unavailableReason(of: error) == expected)
            #expect(expected.isRequestRestriction)
        }
    }
}

/// The ultra-constrained (satellite) reason, which the system names from iOS 26.1 on.
private var ultraConstrainedReason: [(URLError.NetworkUnavailableReason, NetworkUnavailableReason)] {
    if #available(iOS 26.1, macOS 26.1, *) { [(.ultraConstrained, .requestForbidsConstrained)] } else { [] }
}
