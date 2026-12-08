import Foundation
import ListeningContracts
import TTSControl

/// Reads the status line and the few headers anyone uses. Called by `SynthesisTransfer`
/// when a response starts.
enum ResponseHeadParser {
    static func head(of response: HTTPURLResponse) -> ResponseHead {
        ResponseHead(
            status: response.statusCode,
            contentType: mediaType(response.value(forHTTPHeaderField: "Content-Type")),
            retryAfterSeconds: retryAfterSeconds(
                response.value(forHTTPHeaderField: "Retry-After"), date: response.value(forHTTPHeaderField: "Date")))
    }

    /// "Audio/MPEG; codecs=mp3" -> "audio/mpeg"; nil for a missing or empty header.
    static func mediaType(_ header: String?) -> String? {
        guard let type = header?.split(separator: ";", omittingEmptySubsequences: false).first else { return nil }
        let trimmed = type.trimmingCharacters(in: .whitespaces).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `Retry-After` as seconds from now. The header is a number of seconds or an HTTP
    /// date; a date is measured against the response's own `Date` header, because the
    /// provider has no wall clock and the device's may be wrong. Without that header a
    /// dated value is ignored.
    static func retryAfterSeconds(_ header: String?, date: String?) -> TimeInterval? {
        guard let value = header?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = Double(value) {
            return seconds.isFinite && seconds >= 0 ? seconds : nil
        }
        guard let until = httpDate(value), let sentAt = date.flatMap(httpDate) else { return nil }
        return max(0, until.timeIntervalSince(sentAt))
    }

    /// The three date forms of RFC 9110 section 5.6.7.
    static func httpDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return httpDateFormatters.lazy.compactMap { $0.date(from: trimmed) }.first
    }

    /// Made once, not per call: a configured `DateFormatter` is safe to parse with on any
    /// thread, and nothing changes these after this.
    private static let httpDateFormatters: [DateFormatter] =
        ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"].map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            return formatter
        }
}

/// What an error answer says beyond its status (PLAN 6.7 `rateLimited`, `quotaExhausted`).
/// Called by `SynthesisTransfer` for a response whose status is not 2xx.
enum ServerHintParser {
    /// As much of an error body as is read. The wording looked for stands at its start.
    static let bodyLimit = 8_192

    /// - Parameter retryAfterSeconds: the header, which wins over a wait stated in the body.
    static func hints(retryAfterSeconds: TimeInterval?, body: Data) -> ServerHints {
        let text = String(decoding: body.prefix(bodyLimit), as: UTF8.self).lowercased()
        return ServerHints(
            retryAfter: retryAfterSeconds ?? statedWait(in: text),
            bodyMentionsQuota: text.contains("quota"),
            replenishAfter: replenishTime(in: text))
    }

    /// "try again in 26 seconds", "retry after 2 minutes", and OpenAI's short forms "try
    /// again in 20s", "1.5s" and "120ms", also compound ones such as "6m0s" or "1h2m3s".
    static func statedWait(in text: String) -> TimeInterval? {
        let compound = /(?:try again|retry)\s+(?:in|after)\s+((?:\d{1,9}(?:\.\d+)?(?:ms|h|m|s))+)\b/
        if let match = text.firstMatch(of: compound) {
            var total: TimeInterval = 0
            for part in match.1.matches(of: /(\d{1,9}(?:\.\d+)?)(ms|h|m|s)/) {
                guard let amount = Double(part.1) else { return nil }
                switch part.2 {
                case "ms": total += amount / 1_000
                case "m": total += amount * 60
                case "h": total += amount * 3_600
                default: total += amount
                }
            }
            return total
        }
        let pattern = /(?:try again|retry)\s+(?:in|after)\s+(\d{1,9}(?:\.\d+)?)\s*(milliseconds?|ms|seconds?|secs?|s|minutes?|mins?|m|hours?|h)\b/
        guard let match = text.firstMatch(of: pattern), let amount = Double(match.1) else { return nil }
        switch match.2 {
        case "millisecond", "milliseconds", "ms": return amount / 1_000
        case "minute", "minutes", "min", "mins", "m": return amount * 60
        case "hour", "hours", "h": return amount * 3_600
        default: return amount
        }
    }

    /// "replenished in 2.03:04:05" (days.hours:minutes:seconds, the days optional).
    static func replenishTime(in text: String) -> TimeInterval? {
        let pattern = /replenish\w*\s+in\s+(?:(\d{1,4})\.)?(\d{1,2}):(\d{2}):(\d{2})/
        guard let match = text.firstMatch(of: pattern),
              let hours = Double(match.2), let minutes = Double(match.3), let seconds = Double(match.4) else { return nil }
        let days = match.1.flatMap { Double($0) } ?? 0
        return days * 86_400 + hours * 3_600 + minutes * 60 + seconds
    }
}
