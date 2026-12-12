import CoreModel
import ListeningShared

// Chapters being made off the library's actor (decision 121): a shown chapter under the
// book's text rules, a prepared chapter under its pronunciations. A rule has no time limit,
// so either may take any time at all; what the two share is here, so that both have the
// same two ways out (the rules change, nobody waits any more).

/// One chapter being made off the actor, and the requests that wait for it. It is of what
/// its book's chapters are made from now (the rules, the stored text): when that changes it
/// is given up (`ChapterFlights.giveUp`), and so it is when the last request leaves (its
/// task canceled). Either way its task is canceled, which stops the matching.
struct ChapterFlight<Value: Sendable> {
    let id: Int
    let task: Task<Void, Never>
    var waiters: [Int: CheckedContinuation<FlightEnd<Value>, Never>] = [:]
}

/// How the wait for a `ChapterFlight` ended for one request.
enum FlightEnd<Value: Sendable>: Sendable {
    case made(Value)
    /// The flight was given up (what it was made from changed): the chapter is made again.
    case givenUp
    /// The request's own task was canceled: it no longer waits.
    case left
}

/// The flights of one kind, by chapter. A flight listed has somebody waiting, or is about
/// to: the turn on the actor that starts one goes on to wait for it.
struct ChapterFlights<Value: Sendable> {
    private var flights: [ChapterKey: ChapterFlight<Value>] = [:]
    private var lastFlightID = 0
    private var lastWaiterID = 0

    var isEmpty: Bool { flights.isEmpty }

    subscript(key: ChapterKey) -> ChapterFlight<Value>? { flights[key] }

    /// The id of a flight about to be started: its task names it when it lands.
    mutating func nextFlightID() -> Int {
        lastFlightID += 1
        return lastFlightID
    }

    mutating func start(_ flightID: Int, key: ChapterKey, task: Task<Void, Never>) {
        flights[key] = ChapterFlight(id: flightID, task: task)
    }

    mutating func nextWaiterID() -> Int {
        lastWaiterID += 1
        return lastWaiterID
    }

    /// Lists a request as waiting for the flight; one that was given up meanwhile is
    /// answered so at once.
    mutating func wait(
        _ continuation: CheckedContinuation<FlightEnd<Value>, Never>, waiter: Int, flight flightID: Int, key: ChapterKey
    ) {
        guard flights[key]?.id == flightID else {
            continuation.resume(returning: .givenUp)
            return
        }
        flights[key]?.waiters[waiter] = continuation
    }

    /// The flight's task ended: its chapter goes to everyone waiting (nil: the work was
    /// stopped, and they have it made again). Not for a flight given up meanwhile, whose
    /// waiters were told so.
    mutating func land(_ value: Value?, flight flightID: Int, key: ChapterKey) {
        guard let flight = flights[key], flight.id == flightID else { return }
        flights[key] = nil
        for waiter in flight.waiters.values { waiter.resume(returning: value.map { .made($0) } ?? .givenUp) }
    }

    /// A waiter's task was canceled. The flight of a chapter nobody waits for any more is
    /// given up: canceled, which stops its matching and gives its slot back.
    mutating func leave(flight flightID: Int, key: ChapterKey, waiter: Int) {
        guard var flight = flights[key], flight.id == flightID,
              let continuation = flight.waiters.removeValue(forKey: waiter)
        else { return }
        continuation.resume(returning: .left)
        if flight.waiters.isEmpty {
            flight.task.cancel()
            flights[key] = nil
        } else {
            flights[key] = flight
        }
    }

    /// Gives up the flights of the chapters `concerns` holds for: their tasks are canceled,
    /// which stops the matching inside a regex as well, and whoever waits for one has the
    /// chapter made again.
    mutating func giveUp(where concerns: (ChapterKey) -> Bool) {
        for (key, flight) in flights where concerns(key) {
            flight.task.cancel()
            flights[key] = nil
            for waiter in flight.waiters.values { waiter.resume(returning: .givenUp) }
        }
    }
}

/// What a flight makes, and where the library lists the flights that make it.
protocol FlightProduct: Sendable {
    static func withFlights<Result>(
        of library: isolated BookLibrary, _ body: (inout ChapterFlights<Self>) -> Result
    ) -> Result
}

extension ServedChapter: FlightProduct {
    static func withFlights<Result>(
        of library: isolated BookLibrary, _ body: (inout ChapterFlights<ServedChapter>) -> Result
    ) -> Result {
        body(&library.showing)
    }
}

extension PreparedChapter: FlightProduct {
    static func withFlights<Result>(
        of library: isolated BookLibrary, _ body: (inout ChapterFlights<PreparedChapter>) -> Result
    ) -> Result {
        body(&library.preparing)
    }
}

extension BookLibrary {
    /// Waits for the flight to land, to be given up, or for the caller's task to be
    /// canceled, whichever comes first. A waiter that leaves does not wait for the matching
    /// to stop; the last one to leave stops it.
    func flightEnd<Value: FlightProduct>(_ flightID: Int, key: ChapterKey, of _: Value.Type) async -> FlightEnd<Value> {
        let waiter = Value.withFlights(of: self) { $0.nextWaiterID() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Value.withFlights(of: self) { $0.wait(continuation, waiter: waiter, flight: flightID, key: key) }
            }
        } onCancel: {
            // After the waiter is listed: the handler's turn on the actor comes after the
            // one that lists it, also when the task was canceled before it came here.
            Task { await self.leave(flightID, key: key, waiter: waiter, of: Value.self) }
        }
    }

    /// The flight's task ended (`ChapterFlights.land`).
    func landed<Value: FlightProduct>(_ value: Value?, flight flightID: Int, key: ChapterKey) {
        Value.withFlights(of: self) { $0.land(value, flight: flightID, key: key) }
    }

    private func leave<Value: FlightProduct>(_ flightID: Int, key: ChapterKey, waiter: Int, of _: Value.Type) {
        Value.withFlights(of: self) { $0.leave(flight: flightID, key: key, waiter: waiter) }
    }
}
