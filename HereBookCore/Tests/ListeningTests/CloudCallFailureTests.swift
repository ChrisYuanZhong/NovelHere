import AzureTTS
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import Listening

/// design-2 §7.2's table: what each answer of a one-off call means, from status codes and
/// `URLError` codes, plus the cases that are not answers (`.needsConsent`, `.badAudio`,
/// `.spendGuard`).
@Suite struct CloudCallFailureTests {
    static func status(_ code: Int) -> OneOffResponse {
        OneOffResponse(outcome: .httpStatus(code), status: code)
    }

    static func urlError(_ code: Int, outcome: AttemptOutcome = .neverSent(.connection)) -> OneOffResponse {
        OneOffResponse(outcome: outcome, urlErrorCode: code)
    }

    static func map(_ response: OneOffResponse, unsaved: Bool = true, otherAnswered: Bool? = nil) -> CloudCallFailure? {
        CloudCallFailure.from(response, regionID: "eastasia", keyIsUnsaved: unsaved, otherRegionAnswered: otherAnswered)
    }

    @Test func aWholeTwoHundredIsNoFailure() {
        #expect(Self.map(OneOffResponse(outcome: .complete, status: 200)) == nil)
        // A 2xx that ended early was not answered whole.
        #expect(Self.map(OneOffResponse(outcome: .startedThenDropped, status: 200)) == .cannotReach)
    }

    @Test(arguments: [-1009, -1020, -1018])
    func noPathIsOffline(code: Int) {
        #expect(Self.map(Self.urlError(code, outcome: .neverSent(.noPath))) == .offline)
    }

    @Test func iOSRefusingTheRequestIsOffline() {
        let refused = OneOffResponse(outcome: .neverSent(.noPath), urlErrorCode: -1009, unavailableReason: .cellularDenied)
        #expect(Self.map(refused) == .offline)
    }

    @Test(arguments: [-1001, -1004, -1005])
    func noAnswerIsCannotReach(code: Int) {
        #expect(Self.map(Self.urlError(code)) == .cannotReach)
    }

    /// -1003 / -1006: a listed region's DNS failure is a network problem; a typed region
    /// is "no such region" only when a keyless check of a listed region answered.
    @Test(arguments: [-1003, -1006])
    func nameResolution(code: Int) {
        let failed = Self.urlError(code, outcome: .neverSent(.dns))
        #expect(CloudCallFailure.isNameResolutionFailure(failed))
        #expect(Self.map(failed) == .cannotReach)
        #expect(Self.map(failed, otherAnswered: false) == .cannotReach)
        #expect(Self.map(failed, otherAnswered: true) == .noSuchRegion(regionID: "eastasia"))
        #expect(CloudCallFailure.noSuchRegion(regionID: "x").field == .region)
    }

    @Test(arguments: [-1200, -1201, -1202, -1203, -1204, -1205, -1206])
    func tlsIsABlockingNetwork(code: Int) {
        #expect(Self.map(Self.urlError(code, outcome: .neverSent(.tls))) == .blockedNetwork)
    }

    @Test func statusCodes() {
        #expect(Self.map(Self.status(401)) == .keyRejected(regionID: "eastasia"))
        #expect(Self.map(Self.status(403)) == .resourceRefused)
        #expect(Self.map(Self.status(429)) == .busy)
        #expect(Self.map(Self.status(500)) == .serverProblem)
        #expect(Self.map(Self.status(503)) == .serverProblem)
        #expect(Self.map(Self.status(400)) == .badRequest(status: 400))
        #expect(Self.map(Self.status(404)) == .badRequest(status: 404))
        #expect(Self.map(Self.status(302)) == .blockedNetwork)
        #expect(CloudCallFailure.keyRejected(regionID: "x").field == .key)
    }

    /// What never left the device.
    @Test func localFailures() {
        func local(_ failure: LocalRequestFailure) -> OneOffResponse {
            OneOffResponse(outcome: .neverSent(failure.neverSentCause), localFailure: failure)
        }
        #expect(Self.map(local(.spendGuard)) == .spendGuard)
        #expect(Self.map(local(.configUnusable), unsaved: true) == .invalidKey)
        #expect(Self.map(local(.configUnusable), unsaved: false) == .missingKey)
        #expect(Self.map(local(.secretStoreUnavailable)) == .keyUnavailable)
        #expect(Self.map(local(.nothingToSay)) == .badRequest(status: nil))
    }

    @Test func theCallersCancelIsCanceled() {
        let canceled = OneOffResponse(outcome: .neverSent(.canceled), urlErrorCode: -999, canceledByCaller: true)
        #expect(Self.map(canceled) == .canceled)
    }

    /// A 2xx voice list: voices are fine, JSON without voices is "no voices", anything else
    /// is a portal or a filter.
    @Test func aTwoHundredVoiceListByItsBody() throws {
        let voices = try AzureVoiceInfo.decodeList(Data(#"[{"ShortName":"zh-CN-XiaoxiaoNeural","Locale":"zh-CN"}]"#.utf8))
        #expect(CloudCallFailure.voiceListFailure(body: Data(), voices: voices) == nil)
        #expect(CloudCallFailure.voiceListFailure(body: Data("[]".utf8), voices: []) == .noVoices)
        #expect(CloudCallFailure.voiceListFailure(body: Data(#"{"a":1}"#.utf8), voices: nil) == .noVoices)
        #expect(CloudCallFailure.voiceListFailure(body: Data("<html>Sign in</html>".utf8), voices: nil) == .blockedNetwork)
        #expect(CloudCallFailure.noVoices.field == .region)
    }

    @Test func theRestShowUnderTheKey() {
        for failure: CloudCallFailure in [.needsConsent, .badAudio, .spendGuard, .offline, .busy, .invalidKey] {
            #expect(failure.field == .key)
        }
    }
}
