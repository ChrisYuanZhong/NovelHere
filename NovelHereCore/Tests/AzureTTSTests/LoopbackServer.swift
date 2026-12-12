import Foundation
import Network
import Synchronization

/// An HTTP/1.1 request as the loopback server read it.
struct ReceivedRequest: Sendable {
    var method: String
    var path: String
    /// Names lowercased.
    var headers: [String: String]
    /// As much of the body as was read.
    var body = Data()
    /// The index of the connection it arrived on (0 for the first one accepted).
    var connection = 0

    var declaredBodyLength: Int { headers["content-length"].flatMap(Int.init) ?? 0 }
}

/// One accepted connection of the loopback server, driven step by step by a test's script.
final class ServerConnection: Sendable {
    private let connection: NWConnection
    private let index: Int
    private let unread = Mutex(Data())
    private let record: @Sendable (ReceivedRequest) -> Void

    init(_ connection: NWConnection, index: Int, record: @escaping @Sendable (ReceivedRequest) -> Void) {
        self.connection = connection
        self.index = index
        self.record = record
    }

    /// False at the end of the stream or on an error.
    private func receiveMore() async -> Bool {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, _ in
                guard let data, !data.isEmpty else { return continuation.resume(returning: false) }
                unread.withLock { $0.append(data) }
                continuation.resume(returning: true)
            }
        }
    }

    /// The request line and headers; nil when the peer went away first.
    func readHead() async -> ReceivedRequest? {
        let terminator = Data("\r\n\r\n".utf8)
        while true {
            let head: Data? = unread.withLock { unread in
                guard let end = unread.range(of: terminator) else { return nil }
                let head = unread.subdata(in: unread.startIndex..<end.lowerBound)
                unread = unread.subdata(in: end.upperBound..<unread.endIndex)
                return head
            }
            if let head { return Self.parse(head) }
            guard await receiveMore() else { return nil }
        }
    }

    /// Up to `count` bytes of body; fewer when the peer went away.
    func readBody(upTo count: Int) async -> Data {
        while unread.withLock({ $0.count }) < count {
            guard await receiveMore() else { break }
        }
        return unread.withLock { unread in
            let body = unread.prefix(count)
            unread = unread.subdata(in: unread.startIndex + body.count..<unread.endIndex)
            return Data(body)
        }
    }

    /// A whole request, recorded with the server; nil when the peer went away first.
    func readRequest() async -> ReceivedRequest? {
        guard var request = await readHead() else { return nil }
        request.body = await readBody(upTo: request.declaredBodyLength)
        guard request.body.count == request.declaredBodyLength else { return nil }
        request.connection = index
        record(request)
        return request
    }

    func send(_ data: Data) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: data, completion: .contentProcessed { _ in continuation.resume() })
        }
    }

    func send(_ text: String) async {
        await send(Data(text.utf8))
    }

    /// One chunk of a `Transfer-Encoding: chunked` body.
    func sendChunk(_ data: Data) async {
        await send(Data("\(String(data.count, radix: 16))\r\n".utf8) + data + Data("\r\n".utf8))
    }

    func sendLastChunk() async {
        await send("0\r\n\r\n")
    }

    /// Closes the connection. With request bytes still unread the peer sees a reset.
    func close() {
        connection.cancel()
    }

    private static func parse(_ head: Data) -> ReceivedRequest? {
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return ReceivedRequest(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers)
    }
}

/// A plain-HTTP server on 127.0.0.1 for the transport tests: every accepted connection is
/// handed to the test's script, which reads and answers (or does not) step by step. It is
/// what lets a test produce real `URLSessionTaskMetrics` for each row of PLAN 6.7's cost
/// table without the internet.
final class LoopbackServer: Sendable {
    /// The connection and its index (0 for the first one accepted).
    typealias Script = @Sendable (ServerConnection, Int) async -> Void

    private struct State {
        var connections = 0
        var requests: [ReceivedRequest] = []
    }

    private let listener: NWListener
    private let state = Mutex(State())

    private init(listener: NWListener) {
        self.listener = listener
    }

    /// Valid once `start` has returned.
    var port: Int { Int(listener.port?.rawValue ?? 0) }

    /// Connections accepted so far. A request that URLSession sent again by itself would
    /// show here (or in `requests`).
    var connectionCount: Int { state.withLock { $0.connections } }

    /// Every request read completely with `ServerConnection.readRequest`.
    var requests: [ReceivedRequest] { state.withLock { $0.requests } }

    static func start(_ script: @escaping Script) async throws -> LoopbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let server = LoopbackServer(listener: listener)
        let queue = DispatchQueue(label: "LoopbackServer")
        listener.newConnectionHandler = { [weak server] connection in
            guard let server else { return connection.cancel() }
            let index = server.state.withLock { state in
                state.connections += 1
                return state.connections - 1
            }
            connection.start(queue: queue)
            let accepted = ServerConnection(connection, index: index) { [weak server] request in
                server?.state.withLock { $0.requests.append(request) }
            }
            Task { await script(accepted, index) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    listener?.stateUpdateHandler = nil
                    continuation.resume()
                case .failed(let error):
                    listener?.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return server
    }

    /// A port on 127.0.0.1 that nothing listens on: a listener is started there and closed
    /// again.
    static func closedPort() async throws -> Int {
        let server = try await start { connection, _ in connection.close() }
        let port = server.port
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            server.listener.stateUpdateHandler = { state in
                if case .cancelled = state { continuation.resume() }
            }
            server.listener.cancel()
        }
        return port
    }

    deinit {
        listener.cancel()
    }
}
