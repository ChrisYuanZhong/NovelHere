import Foundation
import Testing
import TTSPlanning
@testable import ListeningShared

/// design-3 §5.4: the background task's progress never goes backward.
@Suite struct DownloadProgressTests {
    let id = DownloadID(rawValue: "d")

    func flight(_ characters: Int, received: Int, expected: Int) -> DownloadInFlight {
        DownloadInFlight(downloadID: id, characters: characters, receivedBytes: received, expectedBytes: expected)
    }

    @Test func theInFlightShareIsCappedAt90Percent() {
        #expect(DownloadProgress.actualCompleted(storedCharacters: 100, inFlight: [flight(1_000, received: 500, expected: 1_000)]) == 600)
        #expect(DownloadProgress.actualCompleted(storedCharacters: 0, inFlight: [flight(1_000, received: 5_000, expected: 1_000)]) == 900)
        #expect(DownloadProgress.actualCompleted(storedCharacters: 0, inFlight: [flight(1_000, received: 10, expected: 0)]) == 0)
    }

    @Test func aCutResponseRaisesTheTotalInstead() {
        var progress = DownloadProgress()
        // 1,000 to buy, 900 of the response's share received.
        #expect(progress.update(storedCharacters: 0, holeCharacters: 1_000, inFlight: [flight(1_000, received: 950, expected: 1_000)])
            == (900, 1_000))
        // Cut: nothing kept, all 1,000 to buy again. The ring holds still; the total grows.
        let cut = progress.update(storedCharacters: 0, holeCharacters: 1_000)
        #expect(cut.completed == 900)
        #expect(cut.total == 1_900)
        // Bought again: it moves on and reaches the total exactly.
        #expect(progress.update(storedCharacters: 700, holeCharacters: 300).completed == 900)
        let done = progress.update(storedCharacters: 1_000, holeCharacters: 0)
        #expect(done.completed == 1_000 && done.total == 1_000)
    }

    @Test func completedNeverDecreases() {
        var progress = DownloadProgress()
        var last: Int64 = 0
        let steps: [(stored: Int, holes: Int, received: Int)] = [
            (0, 3_000, 0), (0, 3_000, 800), (1_000, 2_000, 0), (900, 2_100, 100), (1_500, 1_500, 1_000), (3_000, 0, 0),
        ]
        for step in steps {
            let report = progress.update(
                storedCharacters: step.stored, holeCharacters: step.holes,
                inFlight: step.received > 0 ? [flight(1_000, received: step.received, expected: 1_000)] : [])
            #expect(report.completed >= last)
            #expect(report.total >= report.completed)
            last = report.completed
        }
        #expect(progress.reportedCompleted == 3_000 && progress.reportedTotal == 3_000)
    }

    @Test func aDownloadJoiningRaisesTheTotal() {
        var progress = DownloadProgress()
        _ = progress.update(storedCharacters: 500, holeCharacters: 500)
        let joined = progress.update(storedCharacters: 500, holeCharacters: 2_500)
        #expect(joined == (500, 3_000))
    }
}

/// Decision 97: a request in flight moves the progress even when its server sends nothing
/// until the whole piece is made.
@Suite struct DownloadProgressWaitTests {
    let id = DownloadID(rawValue: "d")

    func flight(_ characters: Int, after seconds: TimeInterval, audio: TimeInterval) -> DownloadInFlight {
        DownloadInFlight(
            downloadID: id, characters: characters, receivedBytes: 0, expectedBytes: 1_000, elapsedSeconds: seconds,
            audioSeconds: audio)
    }

    @Test func theWaitedShareGrowsTowardTheCap() {
        #expect(DownloadProgress.share(of: flight(100, after: 0, audio: 20)) == 0)
        #expect(abs(DownloadProgress.share(of: flight(100, after: 20, audio: 20)) - 0.45) < 1e-9)
        let shares = [10.0, 60, 300, 900].map { DownloadProgress.share(of: flight(100, after: $0, audio: 20)) }
        #expect(zip(shares, shares.dropFirst()).allSatisfy { $0 < $1 })
        #expect(shares.allSatisfy { $0 < DownloadProgress.inFlightShareCap })
        // Short audio waits against at least 5 s.
        #expect(abs(DownloadProgress.share(of: flight(4, after: 5, audio: 1)) - 0.45) < 1e-9)
        // Bytes received count when they are ahead.
        let arriving = DownloadInFlight(
            downloadID: id, characters: 100, receivedBytes: 800, expectedBytes: 1_000, elapsedSeconds: 1, audioSeconds: 20)
        #expect(abs(DownloadProgress.share(of: arriving) - 0.8) < 1e-9)
    }

    @Test func aRequestInFlightAlwaysMovesItOn() {
        var progress = DownloadProgress(unitsPerCharacter: 1_000)
        var last = progress.update(storedCharacters: 0, holeCharacters: 2, inFlight: [flight(2, after: 0, audio: 0)], keepsMoving: true)
        #expect(last.completed == 1)
        // Fifteen minutes of a two-character piece, every 2 s: always a little further.
        for tick in 1...450 {
            let report = progress.update(
                storedCharacters: 0, holeCharacters: 2, inFlight: [flight(2, after: Double(tick) * 2, audio: 0)], keepsMoving: true)
            #expect(report.completed > last.completed)
            // Never full while the piece is unstored: the share not yet counted stays in
            // the total, whatever the one-unit nudges added.
            #expect(report.total > report.completed)
            last = report
        }
        // The nudges add at most a unit a tick (a thousandth of a character) past the share.
        #expect(last.completed <= Int64(2 * DownloadProgress.inFlightShareCap * 1_000) + 450)
        // Without a request in flight it holds still.
        #expect(progress.update(storedCharacters: 0, holeCharacters: 2).completed == last.completed)
        // Stored: it reaches the total.
        let done = progress.update(storedCharacters: 2, holeCharacters: 0)
        #expect(done.completed == done.total)
        #expect(done.completed >= 2 * 1_000)
    }
}
