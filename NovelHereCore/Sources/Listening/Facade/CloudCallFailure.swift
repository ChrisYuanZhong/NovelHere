import AzureTTS
import Foundation
import ListeningContracts
import TTSConfig
import TTSControl

/// Why a cloud call outside playback failed (design-2 §7.2, §7.4): the setup's voice list,
/// Refresh, the editor's fetch, Play Sample and the keyless "no such region" check. Typed;
/// the app words each case (design-2 §7.2's table) and shows it under `field`. Holds
/// nothing of the key.
public enum CloudCallFailure: Error, Equatable, Sendable {
    /// No cloud consent: refused before any request was built (PLAN 10).
    case needsConsent
    /// No network path: -1009, -1020, -1018, or iOS refused the request (cellular data off
    /// for NovelHere, for example). Nothing was sent. "No internet connection."
    case offline
    /// -1001, -1004, -1005, a DNS failure for a listed region, or no answer after sending.
    /// "Couldn't reach Azure. Check your connection and try again."
    case cannotReach
    /// A typed region whose host does not resolve while a keyless check of a listed region
    /// answers. "There's no Azure Speech region called “%@”." (the id as typed).
    case noSuchRegion(regionID: String)
    /// A TLS failure (-1200 series), a redirect, or a 2xx voice list that is not JSON: a
    /// portal or a filter answered. "This network blocks Azure or needs you to sign in."
    case blockedNetwork
    /// 401: a wrong key and a key of another region look the same. "The key isn't accepted
    /// in %@. Check the key, and that %@ is the region on the resource's Keys and Endpoint
    /// page." (the region's name, from `regionID`).
    case keyRejected(regionID: String)
    /// 403. "Azure refused this resource. Check that it's enabled in the Azure portal."
    case resourceRefused
    /// 429, or no slot of the key's limiter within 5 s. "Azure is busy. Try again in a
    /// minute."
    case busy
    /// No slot within 5 s on a server that answers one request at a time (Requests at
    /// Once 1): a piece of a book is in flight there. "The server is answering another
    /// request. Try again when it's done."
    case answeringAnotherRequest
    /// 5xx. "Azure had a problem. Try again later."
    case serverProblem
    /// 400 or another 4xx: an app bug. "Azure couldn't use this request."
    case badRequest(status: Int?)
    /// A 2xx voice list with no voices, or JSON that is not a voice list. "Azure sent no
    /// voices for this region."
    case noVoices
    /// A 2xx sample that is not valid MP3 audio. "Azure couldn't use this request."
    case badAudio
    /// The typed key has characters a request header can't carry, or nothing but white
    /// space. Nothing was sent. "This key has characters a key can't have."
    case invalidKey
    /// A saved config has no key stored. Nothing was sent. "No key. Remove this voice and
    /// add it again with its key."
    case missingKey
    /// The Keychain can't be read now (before the first unlock). Nothing was sent.
    case keyUnavailable
    /// The DEBUG spend guard of the simulator's live runs refused the request (design-2
    /// §2.5). Nothing was sent. Never in a Release build.
    case spendGuard
    /// The caller's task was canceled (the setup's Cancel). Nothing to show.
    case canceled
    /// An OpenAI-compatible server's address as typed is not an http or https address
    /// (decision 96). Nothing was sent.
    case invalidAddress
    /// The address answered, but not as an OpenAI-compatible server: its model list is a
    /// web page or not JSON.
    case notOpenAICompatible
    /// An OpenAI-compatible server answered 401 or 403 to a call without a key: it wants
    /// one.
    case serverWantsKey
    /// An OpenAI-compatible server answered 401 or 403 to a call with the key.
    case serverKeyRejected
    /// An OpenAI-compatible server refused the request (another 4xx: an unknown model or
    /// voice, a field it doesn't take), with what it said, when it said something
    /// readable.
    case serverRefused(status: Int, message: String?)

    /// The field a message is shown under (design-2 §7.2, "Shown under").
    public enum Field: Sendable, Equatable {
        case region
        case key
    }

    public var field: Field {
        switch self {
        case .noSuchRegion, .noVoices: .region
        default: .key
        }
    }

    /// Which one-off call an answer belongs to; the mapping differs for a 2xx.
    enum Call: Sendable, Equatable {
        case voiceList
        case sample
        case regionCheck
    }

    /// The failure an answer of the one-off client means (design-2 §7.2's table); nil when
    /// the call succeeded as far as the transport and the status say (a 2xx answer that
    /// arrived whole). The body of a 2xx is judged by the caller (`voiceListFailure`, the
    /// sample's decoding).
    ///
    /// - Parameters:
    ///   - regionID: the region of the call, for the 401 message.
    ///   - keyIsUnsaved: the key was typed in the setup (an unusable key is then the typed
    ///     key's characters), not read from a saved config (then it is a missing key).
    ///   - otherRegionAnswered: for a DNS failure of a typed region (Other Region…), whether
    ///     the keyless check of a listed region answered: true gives `noSuchRegion`; false
    ///     or nil (not asked, or a listed region) gives `cannotReach`, or `offline` when
    ///     that check found no path.
    static func from(
        _ response: OneOffResponse, regionID: String, keyIsUnsaved: Bool, otherRegionAnswered: Bool? = nil
    ) -> CloudCallFailure? {
        if response.canceledByCaller { return .canceled }
        if let local = response.localFailure {
            switch local {
            case .spendGuard: return .spendGuard
            case .configUnusable: return keyIsUnsaved ? .invalidKey : .missingKey
            case .secretStoreUnavailable: return .keyUnavailable
            case .nothingToSay: return .badRequest(status: nil)
            case .sessionRetired: return .cannotReach
            }
        }
        if response.unavailableReason != nil { return .offline }
        if let status = response.status {
            switch status {
            case 200..<300: return response.isSuccess ? nil : .cannotReach
            case 401: return .keyRejected(regionID: regionID)
            case 403: return .resourceRefused
            case 429: return .busy
            case 500..<600: return .serverProblem
            case 300..<400: return .blockedNetwork
            case 400..<500: return .badRequest(status: status)
            default: return .cannotReach
            }
        }
        if let code = response.urlErrorCode {
            switch URLError.Code(rawValue: code) {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
            case .cannotFindHost, .dnsLookupFailed:
                return otherRegionAnswered == true ? .noSuchRegion(regionID: regionID) : .cannotReach
            // TLS and certificates: -1206 ... -1200.
            case .clientCertificateRequired, .clientCertificateRejected, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .secureConnectionFailed:
                return .blockedNetwork
            default: return .cannotReach
            }
        }
        return response.isSuccess ? nil : .cannotReach
    }

    /// The failure an OpenAI-compatible server's answer means (decision 96): Azure's table
    /// for the transport, with the server's own wording for a 403 that explains itself
    /// (OpenAI's "Country, region, or territory not supported", a project without access to
    /// the model), a 429 about the quota (OpenAI's `insufficient_quota`: waiting doesn't
    /// help) and the other 4xx (an unknown model or voice). A 401 never shows its words:
    /// OpenAI's repeats part of the key. Nil when the call succeeded as far as the
    /// transport and the status say.
    static func fromOpenAICompatible(_ response: OneOffResponse, keyIsUnsaved: Bool, sentKey: Bool = true) -> CloudCallFailure? {
        if let status = response.status, response.localFailure == nil, response.unavailableReason == nil,
           !response.canceledByCaller {
            switch status {
            case 401: return sentKey ? .serverKeyRejected : .serverWantsKey
            case 403:
                guard sentKey else { return .serverWantsKey }
                if let message = serverMessage(response.errorBody) { return .serverRefused(status: 403, message: message) }
                return .serverKeyRejected
            case 429 where String(decoding: response.errorBody, as: UTF8.self).lowercased().contains("quota"):
                return .serverRefused(status: 429, message: serverMessage(response.errorBody))
            case 429, 500..<600, 300..<400, 200..<300: break
            case 400..<500: return .serverRefused(status: status, message: serverMessage(response.errorBody))
            default: break
            }
        }
        return from(response, regionID: "", keyIsUnsaved: keyIsUnsaved)
    }

    /// What an error answer says: OpenAI's `{"error": {"message": …}}`, FastAPI's
    /// `{"detail": "…"}` or `{"detail": [{"msg": …}]}`, `{"message": …}`, or short plain
    /// text; at most 300 characters. Nil when there is nothing readable.
    static func serverMessage(_ body: Data) -> String? {
        let message: String?
        if let json = try? JSONValue.parse(body) {
            message = json["error"]?["message"]?.looseString
                ?? json["error"]?.stringValue
                ?? json["detail"]?.stringValue
                ?? json["detail"]?.arrayValue?.compactMap { $0["msg"]?.looseString }.joined(separator: " ")
                ?? json["message"]?.looseString
        } else {
            let text = String(decoding: body, as: UTF8.self)
            message = text.contains("<") ? nil : text
        }
        guard let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.count > 300 ? String(trimmed.prefix(300)) + "…" : trimmed
    }

    /// Whether a DNS failure of a typed region needs the keyless check of a listed region
    /// to tell "no such region" from a network problem.
    static func isNameResolutionFailure(_ response: OneOffResponse) -> Bool {
        guard response.status == nil, response.localFailure == nil, let code = response.urlErrorCode else { return false }
        return [URLError.Code.cannotFindHost, .dnsLookupFailed].contains(URLError.Code(rawValue: code))
    }

    /// The failure of a 2xx voice list by its body: not JSON (`blockedNetwork`, a portal
    /// answered), or JSON without a voice (`noVoices`); nil when it holds voices.
    static func voiceListFailure(body: Data, voices: [AzureVoiceInfo]?) -> CloudCallFailure? {
        if let voices, !voices.isEmpty { return nil }
        guard (try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed])) != nil else {
            return .blockedNetwork
        }
        return .noVoices
    }
}
