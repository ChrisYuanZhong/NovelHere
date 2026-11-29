import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import TTSConfig
import TTSControl

/// A real `CloudGate` with one config, driven far enough to hand out what the contracts
/// are built from: a check permit and a text token. This is the only way to get either,
/// which is the point of both types.
final class GateFixture {
    static let configID = "primary"
    static let config = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
    static let host = HostKey(config.host)
    static let playing = AudioDemand(isPlaying: true, bufferedSeconds: 0)

    var gate = CloudGate<String>()
    let clock = ManualTimeSource(start: 1_000)
    let limiter: SlidingWindowRateLimiter

    /// - Parameter hasSucceededBefore: the config has returned audio before (persisted by
    ///   the app): its transport trouble is then the network's, not a wrong config.
    init(hasSucceededBefore: Bool = false) {
        limiter = SlidingWindowRateLimiter(clock: clock)
        gate.register(Self.configID, host: Self.host, hasSucceededBefore: hasSucceededBefore)
        gate.pathChanged(to: .available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"))), now: clock.now())
    }

    /// The check the gate asks for before the first text on a host.
    func checkPermit() -> CheckPermit? {
        let action = gate.nextAction(for: Self.configID, now: clock.now(), demand: Self.playing, userSize: 300)
        guard case .runReachabilityCheck(let permit) = action else { return nil }
        return permit
    }

    /// Check passed, limiter slot taken, text begun: a token for a piece of `characters`.
    func textToken(characters: Int = 40, counted: Int = 100) -> TextToken<String>? {
        if let permit = checkPermit() {
            guard let check = gate.beginCheck(permit, now: clock.now()) else { return nil }
            gate.finishCheck(check, result: .answered(status: 401, roundTripSeconds: 0.1), now: clock.now())
        }
        let action = gate.nextAction(for: Self.configID, now: clock.now(), demand: Self.playing, userSize: 300)
        guard case .sendText(let permit) = action,
              case .granted(let ticket) = limiter.tryAcquire(.playback, isPlaying: true, bufferedSeconds: 0) else { return nil }
        return gate.beginText(permit, characters: characters, counted: counted, ticket: ticket, now: clock.now())
    }
}

/// Paths of every stored property under `value` whose type is or holds a `String`.
/// `DiagnosticLabel` is the one allowed carrier of text and is not looked into. The type is
/// checked, not the value, so a nil `String?` is found too.
func stringFields(in value: Any, path: String = "") -> [String] {
    let typeName = String(describing: type(of: value))
    if typeName == "DiagnosticLabel" || typeName == "Optional<DiagnosticLabel>" { return [] }
    if typeName.contains("String") { return [path] }
    return Mirror(reflecting: value).children.flatMap {
        stringFields(in: $0.value, path: path + "." + ($0.label ?? "_"))
    }
}

/// A made-up value with the shape of a subscription key (32 hex digits). Not a key.
let keyShapedText = String(repeating: "0a1b2c3d", count: 4)

/// Polls `condition` until it holds, for at most about two seconds. For the few places
/// where a test must wait for another task to reach a suspension point.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// Set once from another task.
final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool { value.withLock { $0 } }

    func set() {
        value.withLock { $0 = true }
    }
}

/// Values collected from another task, in order.
final class Collected<Element: Sendable>: Sendable {
    private let items = Mutex<[Element]>([])

    var values: [Element] { items.withLock { $0 } }

    func append(_ element: Element) {
        items.withLock { $0.append(element) }
    }
}
