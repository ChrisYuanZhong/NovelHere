import Foundation
import ListeningContracts
import Testing
import TTSControl
@testable import AzureTTS

/// One network keeps one identity (found in review). The token used to be the IPv6 routers
/// until an IPv4 router was known and the IPv4 routers from then on, so a dual-stack Wi-Fi
/// network reported two identities in a row. `CloudGate.pathChanged` reads that as a change
/// of network: a new session generation, a check owed and rule 4's early attempt.
@Suite struct PathIdentityTests {
    static let wifi = NetworkInterface(kind: .wifi, name: "en0")
    static let cellular = NetworkInterface(kind: .cellular, name: "pdp_ip0")
    static let router = PathSnapshot.Gateway(address: "192.168.1.1", isIPv4: true)
    static let otherRouter = PathSnapshot.Gateway(address: "10.0.0.1", isIPv4: true)
    static let router6 = PathSnapshot.Gateway(address: "fe80::1%en0", isIPv4: false)

    static func wifiPath(_ gateways: [PathSnapshot.Gateway]) -> PathSnapshot {
        PathSnapshot(status: .satisfied, interfaces: [wifi], gateways: gateways)
    }

    /// The identities one monitor reports for `snapshots`, in order.
    static func identities(_ snapshots: [PathSnapshot]) -> [NetworkIdentity?] {
        var reporter = PathReporter()
        return snapshots.map { reporter.report(for: $0).path.identity }
    }

    @Test func aNetworkKeepsItsIdentityWhenItsIPv4RouterIsKnownSecond() throws {
        let early = Self.wifiPath([Self.router6])
        let later = Self.wifiPath([Self.router, Self.router6])
        let earlyIdentity = try #require(early.report.path.identity)
        let laterIdentity = try #require(later.report.path.identity)

        #expect(laterIdentity.isSameNetwork(as: earlyIdentity))
        #expect(earlyIdentity.networkToken == nil)
        #expect(laterIdentity.networkToken == "192.168.1.1")

        // As one monitor reports it, and as a monitor created in between would.
        let reported = Self.identities([early, later])
        #expect(try #require(reported[1]).isSameNetwork(as: try #require(reported[0])))
        #expect(reported == [earlyIdentity, laterIdentity])
    }

    /// The same flip the other way: the IPv4 lease is lost for a moment.
    @Test func aNetworkKeepsItsIdentityWhenItsIPv4RouterGoesAwayForAMoment() throws {
        let both = Self.wifiPath([Self.router, Self.router6])
        let without = Self.wifiPath([Self.router6])
        let bothIdentity = try #require(both.report.path.identity)
        let withoutIdentity = try #require(without.report.path.identity)

        #expect(withoutIdentity.isSameNetwork(as: bothIdentity))

        // One monitor goes on naming the network while the router is unknown, and when it
        // is back.
        #expect(Self.identities([both, without, Self.wifiPath([]), both]) == [bothIdentity, bothIdentity, bothIdentity, bothIdentity])
    }

    /// Without the token being kept, "cannot tell" stands between the two networks, each
    /// compares as the same network with it, and the gate never sees the move.
    @Test func anotherNetworkIsStillSeenAfterSuchAMoment() throws {
        let home = Self.wifiPath([Self.router, Self.router6])
        let office = Self.wifiPath([Self.otherRouter])
        let reported = Self.identities([home, Self.wifiPath([Self.router6]), office]).compactMap { $0 }
        try #require(reported.count == 3)

        #expect(reported[1].isSameNetwork(as: reported[0]))
        #expect(!reported[2].isSameNetwork(as: reported[1]))
        #expect(reported[2].networkToken == "10.0.0.1")
    }

    /// A token is kept for its interface and for as long as there is a path, no further.
    @Test func nothingIsRememberedAcrossAnotherInterfaceOrNoPath() {
        let home = Self.wifiPath([Self.router])
        let bare = Self.wifiPath([])
        let mobile = PathSnapshot(status: .satisfied, interfaces: [Self.cellular])
        let bareIdentity = NetworkIdentity(primary: Self.wifi)

        #expect(Self.identities([home, mobile, bare]) == [
            NetworkIdentity(primary: Self.wifi, networkToken: "192.168.1.1"), NetworkIdentity(primary: Self.cellular), bareIdentity,
        ])
        #expect(Self.identities([home, PathSnapshot(status: .unsatisfied, interfaces: []), bare]).last == bareIdentity)
        #expect(Self.identities([home, PathSnapshot(status: .requiresConnection, interfaces: []), bare]).last == bareIdentity)
        // A monitor that is created anew starts from what the system says.
        #expect(Self.identities([bare]) == [bareIdentity])
    }

    /// The adapter reports through one `PathReporter` per monitor.
    @Test func eachMonitorKeepsItsOwnToken() async {
        let sources = Collected<PathMonitorTests.ScriptedSource>()
        let monitor = SystemNetworkPathMonitor {
            let source = PathMonitorTests.ScriptedSource()
            sources.append(source)
            return source
        }
        let first = monitor.reports()
        let second = monitor.reports()
        sources.values[0].send(Self.wifiPath([Self.router]))
        sources.values[0].send(Self.wifiPath([Self.router6]))
        sources.values[1].send(Self.wifiPath([Self.router6]))

        var firstReports = first.makeAsyncIterator()
        var secondReports = second.makeAsyncIterator()
        let named = NetworkPathReport(path: .available(NetworkIdentity(primary: Self.wifi, networkToken: "192.168.1.1")))
        #expect(await firstReports.next() == named)
        #expect(await firstReports.next() == named)
        #expect(await secondReports.next() == NetworkPathReport(path: .available(NetworkIdentity(primary: Self.wifi))))
    }
}
