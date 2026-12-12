import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSControl
@testable import AzureTTS

/// The path monitor adapter (PLAN 6.7 rule 1).
@Suite(.timeLimit(.minutes(1)))
struct PathMonitorTests {
    static let wifi = NetworkInterface(kind: .wifi, name: "en0")
    static let cellular = NetworkInterface(kind: .cellular, name: "pdp_ip0")
    static let tunnel = NetworkInterface(kind: .other, name: "utun4")

    @Test func onlyAnUnsatisfiedPathIsNoPath() {
        let none = PathSnapshot(status: .unsatisfied, interfaces: [Self.wifi], unavailableReason: .cellularDenied)
        #expect(none.report == NetworkPathReport(path: .none, unavailableReason: .cellularDenied))

        // Expensive, constrained, waiting for its connection: all of them are a path.
        let weak = PathSnapshot(status: .requiresConnection, interfaces: [Self.cellular], isConstrained: true, isExpensive: true)
        #expect(weak.report == NetworkPathReport(
            path: .available(NetworkIdentity(primary: Self.cellular)), isConstrained: true, isExpensive: true))

        // A path that names no interface is unproven, never "no path".
        #expect(PathSnapshot(status: .requiresConnection, interfaces: []).report == NetworkPathReport(path: .unknown))
        #expect(PathSnapshot(status: .satisfied, interfaces: []).report == NetworkPathReport(path: .unknown))
    }

    /// design-3 §6.3 (C15): NovelHere never opts in to satellite data, so an
    /// ultra-constrained path is no path, and the report says why.
    @Test func aSatellitePathIsNoPath() {
        let satellite = PathSnapshot(
            status: .satisfied, interfaces: [Self.cellular], isConstrained: true, isExpensive: true,
            isUltraConstrained: true)
        #expect(satellite.report == NetworkPathReport(
            path: .none, isConstrained: true, isExpensive: true, isUltraConstrained: true))
        #expect(PathSnapshot(status: .requiresConnection, interfaces: [], isUltraConstrained: true).report.path == .none)
        // The reporter keeps no network across it.
        var reporter = PathReporter()
        #expect(reporter.report(for: satellite).path == .none)
        // Nothing may be sent on it, whatever the allowance (the gate sends nothing with no path).
        #expect(NetworkAllowance(allowsCellular: false).isSatisfied(by: satellite.report))
        // Back on an ordinary path, the flag is gone.
        let ordinary = PathSnapshot(status: .satisfied, interfaces: [Self.cellular], isExpensive: true)
        #expect(!ordinary.report.isUltraConstrained)
        #expect(ordinary.report.path == .available(NetworkIdentity(primary: Self.cellular)))
    }

    @Test func theIdentityTellsNetworksApart() throws {
        let home = PathSnapshot(
            status: .satisfied, interfaces: [Self.wifi, Self.cellular],
            gateways: [.init(address: "192.168.1.1", isIPv4: true)])
        let homeIdentity = try #require(home.report.path.identity)
        #expect(home.report.path == .available(
            NetworkIdentity(primary: Self.wifi, networkToken: "192.168.1.1"), interfaces: [Self.wifi, Self.cellular]))

        // The same network once its IPv6 router is known too.
        var later = home
        later.gateways.append(.init(address: "fe80::1%en0", isIPv4: false))
        let laterIdentity = try #require(later.report.path.identity)
        #expect(laterIdentity.isSameNetwork(as: homeIdentity))

        // Another Wi-Fi network, the cellular network, and the same Wi-Fi with a VPN up.
        var office = home
        office.gateways = [.init(address: "10.0.0.1", isIPv4: true)]
        let officeIdentity = try #require(office.report.path.identity)
        #expect(!officeIdentity.isSameNetwork(as: homeIdentity))

        var mobile = home
        mobile.interfaces = [Self.cellular]
        mobile.gateways = []
        let mobileIdentity = try #require(mobile.report.path.identity)
        #expect(!mobileIdentity.isSameNetwork(as: homeIdentity))

        var tunneled = home
        tunneled.interfaces = [Self.tunnel, Self.wifi]
        let tunneledIdentity = try #require(tunneled.report.path.identity)
        #expect(tunneledIdentity.vpnActive)
        #expect(!tunneledIdentity.isSameNetwork(as: homeIdentity))
        #expect(!homeIdentity.vpnActive)

        // Several IPv4 routers name the network together, in any order. IPv6 routers never
        // do (`PathIdentityTests`): a network that has only those has no token.
        var twoRouters = home
        twoRouters.gateways = [.init(address: "192.168.1.2", isIPv4: true), .init(address: "192.168.1.1", isIPv4: true)]
        #expect(twoRouters.report.path.identity?.networkToken == "192.168.1.1,192.168.1.2")
        let v6 = PathSnapshot(
            status: .satisfied, interfaces: [Self.wifi],
            gateways: [.init(address: "fe80::2", isIPv4: false), .init(address: "fe80::1", isIPv4: false)])
        #expect(v6.report.path.identity?.networkToken == nil)
        #expect(PathSnapshot(status: .satisfied, interfaces: [Self.wifi]).report.path.identity?.networkToken == nil)
    }

    /// A scripted stand-in for one system monitor.
    final class ScriptedSource: PathUpdateSource {
        private struct State {
            var onUpdate: (@Sendable (PathSnapshot) -> Void)?
            var isCancelled = false
        }

        private let state = Mutex(State())

        var isStarted: Bool { state.withLock { $0.onUpdate != nil } }
        var isCancelled: Bool { state.withLock { $0.isCancelled } }

        func start(_ onUpdate: @escaping @Sendable (PathSnapshot) -> Void) {
            state.withLock { $0.onUpdate = onUpdate }
        }

        func cancel() {
            state.withLock { $0.isCancelled = true }
        }

        func send(_ snapshot: PathSnapshot) {
            state.withLock { $0.onUpdate }?(snapshot)
        }
    }

    @Test func everyCallStartsANewMonitorAndEndingTheStreamCancelsIt() async throws {
        let sources = Collected<ScriptedSource>()
        let monitor = SystemNetworkPathMonitor {
            let source = ScriptedSource()
            sources.append(source)
            return source
        }
        #expect(sources.values.isEmpty)

        // A stream that is dropped at once, and one that is read.
        _ = monitor.reports()
        let second = monitor.reports()
        #expect(sources.values.count == 2)
        #expect(sources.values.allSatisfy { $0.isStarted })

        // Every update is yielded in order, the first included.
        sources.values[1].send(PathSnapshot(status: .unsatisfied, interfaces: []))
        sources.values[1].send(PathSnapshot(status: .satisfied, interfaces: [Self.wifi]))
        var iterator = second.makeAsyncIterator()
        #expect(await iterator.next() == NetworkPathReport(path: .none))
        #expect(await iterator.next() == NetworkPathReport(path: .available(NetworkIdentity(primary: Self.wifi))))

        // Dropping a stream canceled its monitor and no other.
        #expect(sources.values[0].isCancelled)
        #expect(!sources.values[1].isCancelled)
    }

    @Test func endingTheIterationCancelsTheMonitor() async {
        let source = ScriptedSource()
        let monitor = SystemNetworkPathMonitor { source }
        let reader = Task {
            var count = 0
            for await _ in monitor.reports() { count += 1 }
            return count
        }
        #expect(await eventually { source.isStarted })
        source.send(PathSnapshot(status: .satisfied, interfaces: [Self.wifi]))
        reader.cancel()
        _ = await reader.value
        #expect(source.isCancelled)
    }

    /// The real monitor reports at once, with or without a network.
    @Test func theSystemMonitorDeliversAFirstReport() async {
        let first = Task {
            var iterator = SystemNetworkPathMonitor().reports().makeAsyncIterator()
            return await iterator.next()
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(10))
            first.cancel()
        }
        let report = await first.value
        timeout.cancel()
        #expect(report != nil)
    }
}
