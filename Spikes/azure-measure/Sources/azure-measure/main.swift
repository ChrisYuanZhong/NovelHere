// M0 spike "a": Azure TTS REST measurements (PLAN.md section 12).
// Reads the endpoint, headers and SSML template from an iReadNote-format JSON file at run time.
// The subscription key is never printed or written: every string that leaves this process goes through scrub().

import AVFoundation
import Foundation

// MARK: - Clock

func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }
func msBetween(_ from: UInt64, _ to: UInt64) -> Double { to >= from ? Double(to - from) / 1e6 : 0 }
func secondsSince(_ from: UInt64) -> Double { msBetween(from, nowNs()) / 1000 }

// MARK: - Config

struct SpikeConfig: Sendable {
    let endpoint: URL
    let headers: [String: String]
    let template: String
    let secrets: [String]

    static let contentPlaceholder = "%@content&"

    static func isSensitive(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return ["key", "token", "auth", "secret", "cookie", "signature"].contains { lowered.contains($0) }
    }

    init(path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        var json = try JSONSerialization.jsonObject(with: data)
        if let array = json as? [Any], let first = array.first { json = first }
        guard let root = json as? [String: Any],
              let handles = root["ttsHandles"] as? [[String: Any]], let handle = handles.first,
              let urlString = handle["url"] as? String, let url = URL(string: urlString), url.host != nil,
              let http = handle["httpConfigs"] as? [String: Any],
              let rawHeaders = http["headers"] as? [String: Any],
              let params = handle["params"] as? [String: Any],
              let text = params["text"] as? [Any], text.count > 1, let template = text[1] as? String,
              template.contains(Self.contentPlaceholder)
        else { throw SpikeError.badConfig }
        var headers: [String: String] = [:]
        var secrets: [String] = []
        for (name, value) in rawHeaders {
            let string = "\(value)"
            headers[name] = string
            if Self.isSensitive(name), !string.isEmpty { secrets.append(string) }
        }
        guard !secrets.isEmpty else { throw SpikeError.badConfig }
        self.endpoint = url
        self.headers = headers
        self.template = template
        self.secrets = secrets
    }

    var host: String { endpoint.host ?? "" }

    var voiceName: String {
        guard let range = template.range(of: #"voice name="([^"]+)""#, options: .regularExpression) else { return "?" }
        return String(template[range]).replacingOccurrences(of: "voice name=", with: "").replacingOccurrences(of: "\"", with: "")
    }

    func scrub(_ string: String) -> String {
        secrets.reduce(string) { $0.replacingOccurrences(of: $1, with: "<REDACTED>") }
    }
}

enum SpikeError: Error { case badConfig, usage(String), aborted(String) }

// MARK: - HTTP capture

struct Chunk: Codable, Sendable {
    let tMs: Double
    let bytes: Int
}

struct HTTPRecord: Codable, Sendable {
    var status: Int?
    var error: String?
    var headersMs: Double?
    var firstByteMs: Double?
    var lastByteMs: Double?
    var completeMs: Double = 0
    var bodyBytes = 0
    var chunks: [Chunk] = []
    var responseHeaders: [String: String] = [:]
    var networkProtocol: String?
    var reusedConnection: Bool?
    var connectionSetupMs: Double?   // DNS start -> connect end (TLS included); nil on a reused connection
    var serverTTFBMs: Double?        // request sent -> first response byte, from URLSessionTaskMetrics
}

struct Exchange: Sendable {
    var record: HTTPRecord
    var body: Data
}

// Delegate callbacks arrive on the session queue while run() registers from the caller: state is lock-guarded.
final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Pending {
        let start: UInt64
        var record = HTTPRecord()
        var body = Data()
        let continuation: CheckedContinuation<Exchange, Never>
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private let scrub: @Sendable (String) -> String

    init(scrub: @escaping @Sendable (String) -> String) { self.scrub = scrub }

    func register(_ id: Int, start: UInt64, continuation: CheckedContinuation<Exchange, Never>) {
        lock.withLock { pending[id] = Pending(start: start, continuation: continuation) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let now = nowNs()
        lock.withLock {
            guard var entry = pending[dataTask.taskIdentifier] else { return }
            entry.record.headersMs = msBetween(entry.start, now)
            if let http = response as? HTTPURLResponse {
                entry.record.status = http.statusCode
                for (name, value) in http.allHeaderFields {
                    let key = "\(name)"
                    entry.record.responseHeaders[key] = SpikeConfig.isSensitive(key) ? "<REDACTED>" : scrub("\(value)")
                }
            }
            pending[dataTask.taskIdentifier] = entry
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let now = nowNs()
        lock.withLock {
            guard var entry = pending[dataTask.taskIdentifier] else { return }
            let t = msBetween(entry.start, now)
            if entry.record.firstByteMs == nil { entry.record.firstByteMs = t }
            entry.record.lastByteMs = t
            entry.record.chunks.append(Chunk(tMs: t, bytes: data.count))
            entry.body.append(data)
            pending[dataTask.taskIdentifier] = entry
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        let proto = last.networkProtocolName
        let reused = last.isReusedConnection
        var setup: Double?
        if let begin = last.domainLookupStartDate ?? last.connectStartDate, let end = last.connectEndDate {
            setup = end.timeIntervalSince(begin) * 1000
        }
        var ttfb: Double?
        if let sent = last.requestEndDate ?? last.requestStartDate, let first = last.responseStartDate {
            ttfb = first.timeIntervalSince(sent) * 1000
        }
        lock.withLock {
            guard var entry = pending[task.taskIdentifier] else { return }
            entry.record.networkProtocol = proto
            entry.record.reusedConnection = reused
            entry.record.connectionSetupMs = setup
            entry.record.serverTTFBMs = ttfb
            pending[task.taskIdentifier] = entry
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let now = nowNs()
        let finished: Pending? = lock.withLock { pending.removeValue(forKey: task.taskIdentifier) }
        guard var entry = finished else { return }
        entry.record.completeMs = msBetween(entry.start, now)
        entry.record.bodyBytes = entry.body.count
        if let error {
            let ns = error as NSError
            entry.record.error = scrub("\(ns.domain) \(ns.code): \(ns.localizedDescription)")
        }
        entry.continuation.resume(returning: Exchange(record: entry.record, body: entry.body))
    }
}

// MARK: - Text helpers

func xmlEscape(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

func characterCount(_ text: String) -> Int { text.filter { !$0.isNewline }.count }

func hanCount(_ text: String) -> Int {
    text.unicodeScalars.filter {
        (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) || (0x20000...0x323AF).contains($0.value)
    }.count
}

/// Prefix of `paragraphs` (joined by "\n") cut at the sentence end whose character count is closest to `target`.
func cutPiece(paragraphs: [String], target: Int) -> String {
    let closers: Set<Character> = ["”", "’", "」", "』", "）", ")"]
    let enders: Set<Character> = ["。", "！", "？", "!", "?", "…"]
    let text = paragraphs.joined(separator: "\n")
    let characters = Array(text)
    var best = (distance: Int.max, end: characters.count)
    var count = 0
    for (i, c) in characters.enumerated() {
        if !c.isNewline { count += 1 }
        let next: Character? = i + 1 < characters.count ? characters[i + 1] : nil
        let isEnd: Bool
        if next == nil || next!.isNewline {
            isEnd = !c.isNewline
        } else if enders.contains(c) {
            isEnd = !closers.contains(next!) && !enders.contains(next!)
        } else if closers.contains(c), i > 0, enders.contains(characters[i - 1]) {
            isEnd = true
        } else {
            isEnd = false
        }
        if isEnd, abs(count - target) < best.distance { best = (abs(count - target), i + 1) }
        if count > target + 200 { break }
    }
    return String(characters[..<best.end])
}

func bodyText(_ data: Data, limit: Int = 4000) -> String {
    if data.isEmpty { return "" }
    if let text = String(data: data.prefix(limit), encoding: .utf8) { return text }
    return "<\(data.count) bytes, not UTF-8; first bytes: " + data.prefix(32).map { String(format: "%02x", $0) }.joined() + ">"
}

// MARK: - Audio

/// Duration in seconds by decoding the whole file, plus the duration the file header reports.
func audioDuration(of url: URL) -> (decoded: Double, reported: Double, sampleRate: Double)? {
    guard let file = try? AVAudioFile(forReading: url) else { return nil }
    let format = file.processingFormat
    guard format.sampleRate > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768) else { return nil }
    var frames: Int64 = 0
    while true {
        do { try file.read(into: buffer) } catch { break }
        if buffer.frameLength == 0 { break }
        frames += Int64(buffer.frameLength)
    }
    return (Double(frames) / format.sampleRate, Double(file.length) / format.sampleRate, format.sampleRate)
}

/// Peak level and the silence (below -50 dBFS) at both ends of a file. Offline only, no network.
func inspectAudio(_ url: URL) -> String {
    guard let file = try? AVAudioFile(forReading: url),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32768) else { return "unreadable" }
    let rate = file.processingFormat.sampleRate
    let threshold: Float = 0.00316
    var peak: Float = 0
    var frames: Int64 = 0
    var firstLoud: Int64?
    var lastLoud: Int64 = -1
    while true {
        do { try file.read(into: buffer) } catch { break }
        guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
        for i in 0..<Int(buffer.frameLength) {
            let magnitude = abs(samples[i])
            if magnitude > peak { peak = magnitude }
            if magnitude >= threshold {
                if firstLoud == nil { firstLoud = frames + Int64(i) }
                lastLoud = frames + Int64(i)
            }
        }
        frames += Int64(buffer.frameLength)
    }
    let duration = Double(frames) / rate
    let peakDB = peak > 0 ? 20 * log10(Double(peak)) : -.infinity
    guard let firstLoud else { return String(format: "duration=%.3fs peak=%.1f dBFS all-silent", duration, peakDB) }
    return String(format: "duration=%.3fs rate=%.0f peak=%.1f dBFS leadingSilence=%.3fs trailingSilence=%.3fs",
                  duration, rate, peakDB, Double(firstLoud) / rate, Double(frames - 1 - lastLoud) / rate)
}

// MARK: - Result rows

struct SynthesisRow: Codable {
    var section: String
    var label: String
    var run: Int
    var chars: Int
    var hanChars: Int
    var ssmlUTF8Bytes: Int
    var http: HTTPRecord
    var audioSeconds: Double?
    var audioSecondsReported: Double?
    var audioFile: String?
    var errorBody: String?
}

struct BurstRow: Codable {
    var phase: String
    var index: Int
    var kind: String            // "tts" or "voices"
    var startOffsetS: Double
    var endOffsetS: Double
    var status: Int?
    var error: String?
    var bodyBytes: Int
    var reusedConnection: Bool?
    var retryAfter: String?
}

struct ThrottleCapture: Codable {
    var atOffsetS: Double
    var http: HTTPRecord
    var body: String
}

struct RateLimitResult: Codable {
    var startedAt: String
    var idleWaitS: Double
    var rows: [BurstRow] = []
    var firstThrottle: ThrottleCapture?
    var probes: [BurstRow] = []
    var probeBodies: [String] = []
    var throttleLastedS: Double?
    var firstRequestToRecoveryS: Double?
}

// MARK: - Spike

@MainActor
final class Spike {
    let config: SpikeConfig
    let session: URLSession
    let collector: Collector
    let outDir: URL
    let audioDir: URL

    init(config: SpikeConfig, outDir: URL, audioDir: URL) throws {
        self.config = config
        self.outDir = outDir
        self.audioDir = audioDir
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        let scrubber = config
        self.collector = Collector(scrub: { scrubber.scrub($0) })
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: configuration, delegate: collector, delegateQueue: queue)
    }

    func log(_ line: String) {
        print(config.scrub(line))
        fflush(stdout)
    }

    func write<T: Encodable>(_ value: T, to name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let text = config.scrub(String(decoding: try encoder.encode(value), as: UTF8.self))
        try text.write(to: outDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    // MARK: Requests

    func run(_ request: URLRequest) async -> Exchange {
        let session = self.session
        let collector = self.collector
        let exchange = await withCheckedContinuation { (continuation: CheckedContinuation<Exchange, Never>) in
            let task = session.dataTask(with: request)
            collector.register(task.taskIdentifier, start: nowNs(), continuation: continuation)
            task.resume()
        }
        return exchange
    }

    func baseRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in config.headers where name.lowercased() != "user-agent" {
            if method == "GET", name.lowercased() != "ocp-apim-subscription-key" { continue }
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("tts-measure/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    func ssml(for text: String) -> String {
        config.template.replacingOccurrences(of: SpikeConfig.contentPlaceholder, with: xmlEscape(text))
    }

    func synthesize(ssml: String) async -> Exchange {
        var request = baseRequest(url: config.endpoint, method: "POST")
        request.httpBody = Data(ssml.utf8)
        return await run(request)
    }

    func fetchVoices() async -> Exchange {
        var components = URLComponents()
        components.scheme = "https"
        components.host = config.host
        components.path = "/cognitiveservices/voices/list"
        return await run(baseRequest(url: components.url!, method: "GET"))
    }

    func ledger(section: String, label: String, text: String, status: Int?) {
        let line = "{\"section\":\"\(section)\",\"label\":\"\(label)\",\"chars\":\(characterCount(text)),\"han\":\(hanCount(text)),\"status\":\(status.map(String.init) ?? "null"),\"at\":\"\(ISO8601DateFormatter().string(from: Date()))\"}\n"
        let url = outDir.appendingPathComponent("ledger.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    func abortIfRejected(_ record: HTTPRecord, body: Data) throws {
        if let status = record.status, status == 401 || status == 403 {
            log("ABORT: HTTP \(status). Headers: \(record.responseHeaders). Body: \(bodyText(body))")
            throw SpikeError.aborted("HTTP \(status)")
        }
    }

    func sleep(_ seconds: Double) async {
        if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    }

    func describe(_ r: HTTPRecord) -> String {
        func f(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "-" }
        return "status=\(r.status.map(String.init) ?? "-") headers=\(f(r.headersMs))ms first=\(f(r.firstByteMs))ms last=\(f(r.lastByteMs))ms done=\(f(r.completeMs))ms bytes=\(r.bodyBytes) chunks=\(r.chunks.count) proto=\(r.networkProtocol ?? "-") reused=\(r.reusedConnection.map { "\($0)" } ?? "-")\(r.error.map { " error=\($0)" } ?? "")"
    }

    /// One synthesis with audio saved and decoded when the body is audio.
    func synthesisRow(section: String, label: String, run: Int, text: String, ssmlOverride: String? = nil) async throws -> SynthesisRow {
        let body = ssmlOverride ?? ssml(for: text)
        let exchange = await synthesize(ssml: body)
        ledger(section: section, label: label, text: text, status: exchange.record.status)
        var row = SynthesisRow(section: section, label: label, run: run, chars: characterCount(text), hanChars: hanCount(text),
                               ssmlUTF8Bytes: body.utf8.count, http: exchange.record)
        let stem = "\(section)_\(label)_run\(run)"
        try text.write(to: audioDir.appendingPathComponent("\(stem).txt"), atomically: true, encoding: .utf8)
        let contentType = exchange.record.responseHeaders.first { $0.key.lowercased() == "content-type" }?.value ?? ""
        if exchange.record.status == 200, contentType.lowercased().hasPrefix("audio"), !exchange.body.isEmpty {
            let url = audioDir.appendingPathComponent("\(stem).mp3")
            try exchange.body.write(to: url)
            row.audioFile = url.path
            if let duration = audioDuration(of: url) {
                row.audioSeconds = duration.decoded
                row.audioSecondsReported = duration.reported
            }
        } else {
            row.errorBody = bodyText(exchange.body)
        }
        let meta = "{\"chars\":\(row.chars),\"hanChars\":\(row.hanChars),\"audioSeconds\":\(row.audioSeconds.map { "\($0)" } ?? "null"),\"bytes\":\(exchange.body.count),\"status\":\(exchange.record.status.map(String.init) ?? "null")}\n"
        try meta.write(to: audioDir.appendingPathComponent("\(stem).json"), atomically: true, encoding: .utf8)
        log("[\(section)] \(label) run \(run): chars=\(row.chars) \(describe(exchange.record)) audio=\(row.audioSeconds.map { String(format: "%.2fs", $0) } ?? "-")")
        if let errorBody = row.errorBody, !errorBody.isEmpty { log("    body: \(errorBody)") }
        try abortIfRejected(exchange.record, body: exchange.body)
        return row
    }

    // MARK: A — latency

    func pieces(from passagesPath: String) throws -> [(label: String, runs: Int, text: String)] {
        let paragraphs = try String(contentsOfFile: passagesPath, encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
        return [
            ("80", 2, cutPiece(paragraphs: Array(paragraphs.dropFirst()), target: 80)),
            ("300", 2, cutPiece(paragraphs: paragraphs, target: 300)),
            ("700", 1, cutPiece(paragraphs: paragraphs, target: 700)),
            ("1000", 1, cutPiece(paragraphs: paragraphs, target: 1000)),
        ]
    }

    func plan(passagesPath: String) throws {
        var total = 0
        for piece in try pieces(from: passagesPath) {
            let n = characterCount(piece.text)
            total += n * piece.runs
            log("piece \(piece.label): \(n) chars (\(hanCount(piece.text)) han) x\(piece.runs); ends with: …\(piece.text.suffix(12))")
        }
        log("section A total: \(total) chars. host=\(config.host) voice=\(config.voiceName) request header names=\(config.headers.keys.sorted())")
    }

    func sectionA(passagesPath: String) async throws {
        var rows: [SynthesisRow] = []
        for piece in try pieces(from: passagesPath) {
            for run in 1...piece.runs {
                rows.append(try await synthesisRow(section: "A", label: piece.label, run: run, text: piece.text))
                try write(rows, to: "A-latency.json")
                await sleep(5)
            }
        }
    }

    // MARK: B — edge inputs

    func sectionB() async throws {
        var rows: [SynthesisRow] = []
        let cases: [(String, String, String?)] = [
            ("punctuation", "……！？", nil),
            ("single", "好", nil),
            ("escaped", "甲&乙，一<二，三>二。", nil),
            // Malformed on purpose: <voice> is never closed.
            ("malformed", "好", ssml(for: "好").replacingOccurrences(of: "</voice>", with: "")),
        ]
        for (label, text, override) in cases {
            rows.append(try await synthesisRow(section: "B", label: label, run: 1, text: text, ssmlOverride: override))
            try write(rows, to: "B-edge.json")
            await sleep(4)
        }
    }

    // MARK: C — voices list

    func sectionC() async throws {
        let exchange = await fetchVoices()
        log("[C] voices/list: \(describe(exchange.record))")
        try abortIfRejected(exchange.record, body: exchange.body)
        try write(exchange.record, to: "C-voices-http.json")
        guard exchange.record.status == 200, let list = try? JSONSerialization.jsonObject(with: exchange.body) as? [[String: Any]] else {
            log("    body: \(bodyText(exchange.body))")
            return
        }
        try exchange.body.write(to: outDir.appendingPathComponent("C-voices-full.json"))
        let zh = list.filter { ($0["Locale"] as? String) == "zh-CN" }
        let xiaoxiao = zh.filter { ($0["ShortName"] as? String)?.contains("Xiaoxiao") == true }
        log("    voices=\(list.count) zh-CN=\(zh.count) zh-CN Xiaoxiao=\(xiaoxiao.count)")
        let data = try JSONSerialization.data(withJSONObject: xiaoxiao, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: outDir.appendingPathComponent("C-voices-xiaoxiao.json"))
        log(String(decoding: data, as: UTF8.self))
    }

    // MARK: D — rate limit

    func idleWait(_ seconds: Double) async {
        log("idle wait \(Int(seconds)) s (no requests)…")
        await sleep(seconds)
    }

    func burstRow(phase: String, index: Int, kind: String, origin: UInt64, exchange: Exchange, start: UInt64) -> BurstRow {
        BurstRow(phase: phase, index: index, kind: kind, startOffsetS: msBetween(origin, start) / 1000,
                 endOffsetS: secondsSince(origin), status: exchange.record.status, error: exchange.record.error,
                 bodyBytes: exchange.record.bodyBytes, reusedConnection: exchange.record.reusedConnection,
                 retryAfter: exchange.record.responseHeaders.first { $0.key.lowercased() == "retry-after" }?.value)
    }

    /// Back-to-back single-character requests until the first non-200 or `limit`. Returns true when throttled.
    func burst(phase: String, limit: Int, origin: UInt64, into result: inout RateLimitResult) async throws -> Bool {
        let single = ssml(for: "好")
        for index in 1...limit {
            let start = nowNs()
            let exchange = await synthesize(ssml: single)
            ledger(section: "D", label: phase, text: "好", status: exchange.record.status)
            let row = burstRow(phase: phase, index: index, kind: "tts", origin: origin, exchange: exchange, start: start)
            result.rows.append(row)
            log(String(format: "[%@] #%d t=%.2fs..%.2fs status=%@ bytes=%d", phase, index, row.startOffsetS, row.endOffsetS,
                       row.status.map(String.init) ?? (row.error ?? "-"), row.bodyBytes))
            try abortIfRejected(exchange.record, body: exchange.body)
            if exchange.record.status != 200 {
                if result.firstThrottle == nil {
                    result.firstThrottle = ThrottleCapture(atOffsetS: row.endOffsetS, http: exchange.record, body: bodyText(exchange.body))
                    log("    first non-200 headers: \(exchange.record.responseHeaders)")
                    log("    first non-200 body: \(bodyText(exchange.body))")
                }
                return true
            }
        }
        return false
    }

    /// One single-character probe every `interval` seconds, counted from the throttle, until a 200.
    func probeUntilRecovered(origin: UInt64, throttledAt: UInt64, interval: Double, maxProbes: Int, into result: inout RateLimitResult) async throws {
        let single = ssml(for: "好")
        for index in 1...maxProbes {
            await sleep(Double(index) * interval - secondsSince(throttledAt))
            let start = nowNs()
            let exchange = await synthesize(ssml: single)
            ledger(section: "D", label: "probe", text: "好", status: exchange.record.status)
            let row = burstRow(phase: "probe", index: index, kind: "tts", origin: origin, exchange: exchange, start: start)
            result.probes.append(row)
            result.probeBodies.append(exchange.record.status == 200 ? "" : bodyText(exchange.body))
            log(String(format: "[probe] #%d t=%.2fs (%.1fs after throttle) status=%@ retry-after=%@", index, row.startOffsetS,
                       msBetween(throttledAt, start) / 1000, row.status.map(String.init) ?? (row.error ?? "-"), row.retryAfter ?? "-"))
            try abortIfRejected(exchange.record, body: exchange.body)
            if exchange.record.status == 200 {
                result.throttleLastedS = msBetween(throttledAt, start) / 1000
                result.firstRequestToRecoveryS = row.startOffsetS
                return
            }
        }
    }

    func sectionD(idle: Double, limit: Int) async throws {
        var result = RateLimitResult(startedAt: ISO8601DateFormatter().string(from: Date()), idleWaitS: idle)
        await idleWait(idle)
        let origin = nowNs()
        let throttled = try await burst(phase: "burst", limit: limit, origin: origin, into: &result)
        try write(result, to: "D-ratelimit.json")
        if throttled {
            try await probeUntilRecovered(origin: origin, throttledAt: nowNs(), interval: 10, maxProbes: 40, into: &result)
            try write(result, to: "D-ratelimit.json")
        } else {
            log("[D] no throttle response within \(limit) requests")
        }
    }

    // MARK: E — does voices/list count toward the TTS limit? (optional)

    func sectionE(idle: Double, voicesCalls: Int, limit: Int) async throws {
        var result = RateLimitResult(startedAt: ISO8601DateFormatter().string(from: Date()), idleWaitS: idle)
        await idleWait(idle)
        let origin = nowNs()
        for index in 1...voicesCalls {
            let start = nowNs()
            let exchange = await fetchVoices()
            let row = burstRow(phase: "voices", index: index, kind: "voices", origin: origin, exchange: exchange, start: start)
            result.rows.append(row)
            log(String(format: "[voices] #%d t=%.2fs..%.2fs status=%@ bytes=%d", index, row.startOffsetS, row.endOffsetS,
                       row.status.map(String.init) ?? (row.error ?? "-"), row.bodyBytes))
            try abortIfRejected(exchange.record, body: exchange.body)
        }
        _ = try await burst(phase: "tts-after-voices", limit: limit, origin: origin, into: &result)
        try write(result, to: "E-voices-count.json")
    }

    // MARK: F — window shape (optional): groups of requests at fixed offsets from the first one

    func sectionF(idle: Double, groups: [(at: Double, count: Int)]) async throws {
        var result = RateLimitResult(startedAt: ISO8601DateFormatter().string(from: Date()), idleWaitS: idle)
        await idleWait(idle)
        let origin = nowNs()
        for (number, group) in groups.enumerated() {
            await sleep(group.at - secondsSince(origin))
            let throttled = try await burst(phase: "group\(number + 1)@\(Int(group.at))s", limit: group.count, origin: origin, into: &result)
            try write(result, to: "F-window.json")
            if throttled { break }
        }
    }
}

// MARK: - Entry point

func value(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "inspect" {
    for path in arguments.dropFirst() {
        print("\(URL(fileURLWithPath: path).lastPathComponent): \(inspectAudio(URL(fileURLWithPath: path)))")
    }
    exit(0)
}
guard let command = arguments.first, let configPath = value("--config", in: arguments) else {
    print("usage: azure-measure <plan|A|B|C|D|E|F> --config <ireadnote.json> [--passages <txt>] [--out <dir>] [--audio <dir>] [--idle <s>] [--limit <n>] [--groups 0:10,40:10,65:15]\n       azure-measure inspect <audio file>...")
    exit(64)
}

do {
    let config = try SpikeConfig(path: configPath)
    let spike = try Spike(config: config,
                          outDir: URL(fileURLWithPath: value("--out", in: arguments) ?? "out"),
                          audioDir: URL(fileURLWithPath: value("--audio", in: arguments) ?? "/tmp/hb_spike_audio"))
    let passages = value("--passages", in: arguments) ?? "passages.txt"
    let idle = Double(value("--idle", in: arguments) ?? "70") ?? 70
    let limit = Int(value("--limit", in: arguments) ?? "30") ?? 30
    spike.log("== \(command) at \(ISO8601DateFormatter().string(from: Date())) host=\(config.host) voice=\(config.voiceName)")
    switch command {
    case "plan": try spike.plan(passagesPath: passages)
    case "A": try await spike.sectionA(passagesPath: passages)
    case "B": try await spike.sectionB()
    case "C": try await spike.sectionC()
    case "D": try await spike.sectionD(idle: idle, limit: limit)
    case "E": try await spike.sectionE(idle: idle, voicesCalls: Int(value("--voices", in: arguments) ?? "10") ?? 10, limit: limit)
    case "F":
        let groups = (value("--groups", in: arguments) ?? "0:10,40:10,65:15").split(separator: ",").compactMap { item -> (at: Double, count: Int)? in
            let parts = item.split(separator: ":")
            guard parts.count == 2, let at = Double(parts[0]), let count = Int(parts[1]) else { return nil }
            return (at, count)
        }
        try await spike.sectionF(idle: idle, groups: groups)
    default:
        print("unknown command \(command)")
        exit(64)
    }
} catch SpikeError.aborted(let reason) {
    print("aborted: \(reason)")
    exit(2)
} catch SpikeError.badConfig {
    print("config file is not in the expected shape")
    exit(65)
} catch {
    print("failed: \(type(of: error))")
    exit(1)
}
