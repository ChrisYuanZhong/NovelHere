import Foundation

/// The background task's progress, in TTS characters, which never goes backward (design-3
/// §5.4). A ring that moves back can read as a stall to the system and to the person; the
/// system ends tasks that show no progress.
///
/// - Actual completed: the characters the active downloads stored since they joined, plus
///   each response in flight's received share (bytes received ÷ expected bytes × its
///   characters), capped at 90% of its characters until it is stored.
/// - Actual total: what they stored since they joined plus their holes now (a response in
///   flight is still a hole).
/// - Reported completed = max(last reported, actual completed). Reported total = reported
///   completed + (actual total − actual completed). So when a response is cut (nothing of
///   it is kept), the ring holds still and the total grows by the share it had counted.
public struct DownloadProgress: Sendable, Hashable {
    /// A response's share counts toward completed at most this much until it is stored.
    public static let inFlightShareCap = 0.9

    public private(set) var reportedCompleted: Int64
    public private(set) var reportedTotal: Int64

    public init() {
        reportedCompleted = 0
        reportedTotal = 0
    }

    /// Completed characters now, in `Double`: stored plus the capped in-flight shares.
    public static func actualCompleted(storedCharacters: Int, inFlight: [DownloadInFlight]) -> Double {
        let arriving = inFlight.reduce(0.0) { sum, flight in
            guard flight.characters > 0, flight.expectedBytes > 0 else { return sum }
            let share = min(Double(flight.receivedBytes) / Double(flight.expectedBytes), inFlightShareCap)
            return sum + share * Double(flight.characters)
        }
        return Double(max(storedCharacters, 0)) + arriving
    }

    /// Takes the downloads' state now and returns what to report.
    /// - `storedCharacters`: characters the active downloads stored since they joined.
    /// - `holeCharacters`: characters they still have to buy, responses in flight included.
    @discardableResult
    public mutating func update(
        storedCharacters: Int, holeCharacters: Int, inFlight: [DownloadInFlight] = []
    ) -> (completed: Int64, total: Int64) {
        let completed = Self.actualCompleted(storedCharacters: storedCharacters, inFlight: inFlight)
        let total = Double(max(storedCharacters, 0) + max(holeCharacters, 0))
        let reported = max(reportedCompleted, Int64(completed.rounded(.down)))
        let remaining = max(total - completed, 0)
        reportedCompleted = reported
        reportedTotal = reported + Int64(remaining.rounded(.up))
        return (reportedCompleted, reportedTotal)
    }
}
