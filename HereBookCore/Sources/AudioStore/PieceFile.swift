import Foundation
import ListeningContracts
import Synchronization

/// The bytes of one piece on disk: the one object its writer and all of its readers share.
///
/// Made by `AudioStore` for a response that is arriving (`StoreSink` appends to it), for a
/// leftover and for a stored piece somebody reads. It is the `PieceByteSource` of all three.
/// Reads and appends run on the caller's thread under a lock and never enter the store's
/// actor, so playback does not wait behind the store's housekeeping; the store alone ends,
/// syncs and removes.
///
/// Invariants:
/// - The descriptor stays valid across the rename from the partial to the final name, so a
///   reader never notices a piece being settled, and after the file's name is deleted for
///   a piece that keeps nothing: its readers read what arrived until they let it go.
/// - `length` only grows, and only while bytes arrive. A read never returns a byte at or
///   past `length`.
/// - After a write failed no further byte is accepted: what follows a gap is not audio.
///   The file may then hold the part of the chunk that did fit, past `length`; such a
///   file is never stored (`AudioStore.finish`).
/// - Bytes end once: sealed (the transfer ended clean: a read at the end returns empty
///   data) or broken (`breakOff`: a read at the end throws `PieceReadError.broken`).
/// - Every use of the descriptor except `sync` happens under the lock, so a read cannot
///   race the close in `remove`. `sync` and `remove` are both called from the store's
///   actor only.
final class PieceFile: PieceByteSource {
    private enum Phase {
        case arriving, ended, broken, removed
    }

    private struct State {
        var descriptor: Int32
        var length: Int
        var phase: Phase
        /// `errno` of the write that broke the file.
        var writeFailure: Int32?
        /// Counts appends, the end and the removal, so that a reader which found nothing
        /// can tell whether something happened before it started to wait.
        var changes: UInt64 = 0
        var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
        var lastWaiter: UInt64 = 0
    }

    private enum Attempt {
        case bytes(Data)
        case removed
        case broken
        case failed(Int32)
        case nothingYet(changes: UInt64)
    }

    /// The most one read returns, whatever the caller asks for.
    static let maximumReadLength = 1 << 20

    private let state: Mutex<State>
    private let files: PosixFiles
    private let diagnostics: any DiagnosticsSink
    /// Tells the store that a read failed, so that it reconciles (PLAN 11).
    private let onReadFailure: @Sendable (Int32) async -> Void

    /// Takes ownership of `descriptor`.
    init(
        descriptor: Int32, length: Int, hasEnded: Bool, files: PosixFiles,
        diagnostics: any DiagnosticsSink, onReadFailure: @escaping @Sendable (Int32) async -> Void
    ) {
        state = Mutex(State(descriptor: descriptor, length: length, phase: hasEnded ? .ended : .arriving))
        self.files = files
        self.diagnostics = diagnostics
        self.onReadFailure = onReadFailure
    }

    deinit {
        state.withLock { state in
            if state.descriptor >= 0 { close(state.descriptor) }
        }
    }

    // MARK: - What the store asks

    var length: Int { state.withLock { $0.length } }
    var writeFailure: Int32? { state.withLock { $0.writeFailure } }
    /// The bytes ended broken (`breakOff`): they are not a whole response.
    var isBroken: Bool { state.withLock { $0.phase == .broken } }
    /// The response is still arriving: more bytes may come.
    var isArriving: Bool { state.withLock { $0.phase == .arriving } }
    /// Reads waiting for bytes that have not arrived yet. Tests read it to know when every
    /// reader of a piece still arriving has taken what there is.
    var waitingReads: Int { state.withLock { $0.waiters.count } }

    // MARK: - Reading

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        while true {
            try Task.checkCancellation()
            switch attempt(at: max(offset, 0), maxLength: min(max(maxLength, 1), Self.maximumReadLength)) {
            case .bytes(let data):
                return data
            case .removed:
                throw PieceReadError.removed
            case .broken:
                throw PieceReadError.broken
            case .failed(let code):
                await onReadFailure(code)
                throw PieceReadError.io(code: code)
            case .nothingYet(let changes):
                await waitForChange(after: changes)
            }
        }
    }

    private func attempt(at offset: Int, maxLength: Int) -> Attempt {
        state.withLock { state in
            if state.phase == .removed { return .removed }
            if offset < state.length {
                do throws(FileFailure) {
                    let data = try files.read(state.descriptor, at: offset, count: min(maxLength, state.length - offset))
                    // The file is shorter than the store wrote it: somebody else cut it.
                    return data.isEmpty ? .failed(EIO) : .bytes(data)
                } catch {
                    return .failed(error.code)
                }
            }
            switch state.phase {
            case .ended: return .bytes(Data())
            case .broken: return .broken
            case .arriving, .removed: return .nothingYet(changes: state.changes)
            }
        }
    }

    /// Returns when something has changed since `seen` was read, or when the waiting task
    /// is canceled.
    private func waitForChange(after seen: UInt64) async {
        let id = state.withLock { state in
            state.lastWaiter += 1
            return state.lastWaiter
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let mustWait = state.withLock { state in
                    // The cancellation handler runs after the task is marked canceled, so
                    // it either finds the continuation stored here or this sees the mark.
                    if state.changes != seen || Task.isCancelled { return false }
                    state.waiters[id] = continuation
                    return true
                }
                if !mustWait { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume()
        }
    }

    /// Call with the lock held; resume what it returns after releasing it.
    private static func noteChange(_ state: inout State) -> [CheckedContinuation<Void, Never>] {
        state.changes += 1
        let waiting = Array(state.waiters.values)
        state.waiters = [:]
        return waiting
    }

    // MARK: - Writing

    /// Adds bytes at the end and wakes the readers waiting there.
    func append(_ data: Data) throws(PieceWriteError) {
        let outcome: (waiting: [CheckedContinuation<Void, Never>], error: PieceWriteError?, isNewFailure: Bool)
        outcome = state.withLock { state in
            guard state.phase == .arriving else { return ([], .closed, false) }
            if let code = state.writeFailure { return ([], .io(code: code), false) }
            guard !data.isEmpty else { return ([], nil, false) }
            do throws(FileFailure) {
                try files.write(data, to: state.descriptor, at: state.length)
            } catch {
                state.writeFailure = error.code
                return ([], .io(code: error.code), true)
            }
            state.length += data.count
            return (Self.noteChange(&state), nil, false)
        }
        for waiter in outcome.waiting { waiter.resume() }
        if outcome.isNewFailure, case .io(let code) = outcome.error {
            diagnostics.record(.storage(StorageDiagnostic(.writeFailed, code: Int(code))))
        }
        if let error = outcome.error { throw error }
    }

    /// The transfer ended clean: no more bytes will come, and a read at the end returns
    /// empty data. Does nothing when the bytes have ended already.
    func seal() {
        end(as: .ended)
    }

    /// The transfer broke, or the store could not follow it (decision 81): no more bytes
    /// will come, and a read at the end throws `PieceReadError.broken`, so that a reader
    /// plays every byte that arrived and then learns that they are not a whole response.
    /// Does nothing when the bytes have ended already.
    func breakOff() {
        end(as: .broken)
    }

    private func end(as phase: Phase) {
        let waiting = state.withLock { state in
            guard state.phase == .arriving else { return [CheckedContinuation<Void, Never>]() }
            state.phase = phase
            return Self.noteChange(&state)
        }
        for waiter in waiting { waiter.resume() }
    }

    /// Flushes the file. Outside the lock, so that readers go on while the disk works.
    func sync() throws(FileFailure) {
        let descriptor = state.withLock { $0.descriptor }
        guard descriptor >= 0 else { return }
        try files.sync(descriptor)
    }

    /// The piece is gone: every reader, suspended or not, gets `PieceReadError.removed`
    /// from now on, and an append throws `closed`. The file itself is the store's to delete.
    func remove() {
        let waiting = state.withLock { state in
            guard state.phase != .removed else { return [CheckedContinuation<Void, Never>]() }
            state.phase = .removed
            state.length = 0
            if state.descriptor >= 0 { close(state.descriptor) }
            state.descriptor = -1
            return Self.noteChange(&state)
        }
        for waiter in waiting { waiter.resume() }
    }
}
