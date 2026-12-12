import Foundation

/// The background task's progress, which never goes backward (design-3 §5.4). A ring that
/// moves back can read as a stall to the system and to the person; the system ends tasks
/// that show no progress for about 30 s (decision 97).
///
/// - Actual completed: the characters the active downloads stored since they joined, plus
///   each response in flight's share of its characters, capped at 90% until it is stored:
///   the larger of its received share (bytes received ÷ expected bytes) and its waited share
///   (time since it was sent, against the audio it should come to: 45% after that long,
///   then more ever more slowly), so a server that answers only once the whole piece is made
///   still shows work going on.
/// - Actual total: what they stored since they joined plus their holes now (a response in
///   flight is still a hole).
/// - Reported completed = max(last reported, actual completed). Reported total = reported
///   completed + (actual total − actual completed). So when a response is cut (nothing of
///   it is kept), the ring holds still and the total grows by the share it had counted.
/// - Reported in units of `unitsPerCharacter` (the runner's are thousandths of a character),
///   and with a request in flight (`keepsMoving`) it moves by at least one unit each time.
public struct DownloadProgress: Sendable, Hashable {
    /// A response's share counts toward completed at most this much until it is stored.
    public static let inFlightShareCap = 0.9
    /// The waited share counts against at least this much audio.
    public static let minimumWaitSeconds: TimeInterval = 5

    public let unitsPerCharacter: Int64
    public private(set) var reportedCompleted: Int64
    public private(set) var reportedTotal: Int64

    public init(unitsPerCharacter: Int64 = 1) {
        self.unitsPerCharacter = max(unitsPerCharacter, 1)
        reportedCompleted = 0
        reportedTotal = 0
    }

    /// One response's share of its characters now, 0...`inFlightShareCap`.
    public static func share(of flight: DownloadInFlight) -> Double {
        guard flight.characters > 0 else { return 0 }
        let received = flight.expectedBytes > 0 ? Double(flight.receivedBytes) / Double(flight.expectedBytes) : 0
        let wait = max(flight.audioSeconds, minimumWaitSeconds)
        let waited = flight.elapsedSeconds / (flight.elapsedSeconds + wait) * inFlightShareCap
        return min(max(received, waited), inFlightShareCap)
    }

    /// Completed characters now, in `Double`: stored plus the capped in-flight shares.
    public static func actualCompleted(storedCharacters: Int, inFlight: [DownloadInFlight]) -> Double {
        let arriving = inFlight.reduce(0.0) { $0 + share(of: $1) * Double($1.characters) }
        return Double(max(storedCharacters, 0)) + arriving
    }

    /// Takes the downloads' state now and returns what to report, in units.
    /// - `storedCharacters`: characters the active downloads stored since they joined.
    /// - `holeCharacters`: characters they still have to buy, responses in flight included.
    /// - `keepsMoving`: a request is in flight: report at least one unit more than before.
    @discardableResult
    public mutating func update(
        storedCharacters: Int, holeCharacters: Int, inFlight: [DownloadInFlight] = [], keepsMoving: Bool = false
    ) -> (completed: Int64, total: Int64) {
        let units = Double(unitsPerCharacter)
        let completed = Self.actualCompleted(storedCharacters: storedCharacters, inFlight: inFlight) * units
        let total = Double(max(storedCharacters, 0) + max(holeCharacters, 0)) * units
        var reported = max(reportedCompleted, Int64(completed.rounded(.down)))
        if keepsMoving, reported == reportedCompleted { reported += 1 }
        let remaining = max(total - completed, 0)
        reportedCompleted = reported
        reportedTotal = reported + Int64(remaining.rounded(.up))
        return (reportedCompleted, reportedTotal)
    }
}
