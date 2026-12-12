import Foundation
import Testing
@testable import ListeningShared

@Suite struct StreamBroadcasterTests {
    /// The first `count` values of a stream.
    static func first(_ count: Int, of stream: AsyncStream<Int>) async -> [Int] {
        var values: [Int] = []
        for await value in stream {
            values.append(value)
            if values.count == count { break }
        }
        return values
    }

    @Test func everySubscriberGetsEveryValueInOrder() async {
        let broadcaster = StreamBroadcaster<Int>()
        let one = broadcaster.subscribe()
        let two = broadcaster.subscribe()
        for value in 1...5 { broadcaster.yield(value) }
        #expect(await Self.first(5, of: one) == [1, 2, 3, 4, 5])
        #expect(await Self.first(5, of: two) == [1, 2, 3, 4, 5])
    }

    @Test func aSubscriberGetsOnlyValuesAfterItSubscribedUnlessTheLatestIsReplayed() async {
        let plain = StreamBroadcaster<Int>()
        let replaying = StreamBroadcaster<Int>(replay: .latest)
        for value in 1...3 {
            plain.yield(value)
            replaying.yield(value)
        }
        let late = plain.subscribe()
        let lateReplayed = replaying.subscribe()
        plain.yield(4)
        replaying.yield(4)
        #expect(await Self.first(1, of: late) == [4])
        #expect(await Self.first(2, of: lateReplayed) == [3, 4])
        #expect(plain.latest == 4)
    }

    @Test func newestBufferingSkipsToThePresent() async {
        let broadcaster = StreamBroadcaster<Int>(buffering: .newest)
        let stream = broadcaster.subscribe()
        for value in 1...10 { broadcaster.yield(value) }
        #expect(await Self.first(1, of: stream) == [10])
    }

    @Test func finishEndsEveryStreamAlsoLaterOnes() async {
        let broadcaster = StreamBroadcaster<Int>(replay: .latest)
        let early = broadcaster.subscribe()
        broadcaster.yield(1)
        broadcaster.finish()
        broadcaster.yield(2)
        var seen: [Int] = []
        for await value in early { seen.append(value) }
        #expect(seen == [1])
        var later: [Int] = []
        for await value in broadcaster.subscribe() { later.append(value) }
        #expect(later == [1])
    }

    @Test func aReaderThatStopsIsDropped() async {
        let broadcaster = StreamBroadcaster<Int>()
        let reader = Task {
            for await _ in broadcaster.subscribe() {}
        }
        while broadcaster.subscriberCount == 0 { await Task.yield() }
        reader.cancel()
        await reader.value
        #expect(broadcaster.subscriberCount == 0)
    }
}
