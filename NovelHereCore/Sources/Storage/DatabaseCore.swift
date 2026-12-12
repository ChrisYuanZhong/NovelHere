import Foundation
import GRDB
import ListeningContracts

/// The connection every repository of this module works through: transactions with their
/// errors reduced to `StorageError`, the injected wall clock, and observation.
///
/// Created by `StorageDatabase`; nothing outside the module sees it.
final class DatabaseCore: Sendable {
    let writer: any DatabaseWriter
    let dateSource: any DateSource

    init(writer: any DatabaseWriter, dateSource: any DateSource) {
        self.writer = writer
        self.dateSource = dateSource
    }

    // MARK: - Synchronous access (the contracts of `ListeningContracts` are synchronous)

    func read<T>(_ body: (Database) throws -> T) throws(StorageError) -> T {
        do {
            return try writer.read(body)
        } catch {
            throw Self.storageError(error)
        }
    }

    /// One transaction: everything `body` did is committed, or nothing is.
    func write<T>(_ body: (Database) throws -> T) throws(StorageError) -> T {
        do {
            return try writer.write(body)
        } catch {
            throw Self.storageError(error)
        }
    }

    // MARK: - Asynchronous access (the repositories the UI and `Listening` call directly)

    func asyncRead<T: Sendable>(_ body: @escaping @Sendable (Database) throws -> T) async throws(StorageError) -> T {
        do {
            return try await writer.read(body)
        } catch {
            throw Self.storageError(error)
        }
    }

    /// One transaction, as `write`.
    func asyncWrite<T: Sendable>(_ body: @escaping @Sendable (Database) throws -> T) async throws(StorageError) -> T {
        do {
            return try await writer.write(body)
        } catch {
            throw Self.storageError(error)
        }
    }

    // MARK: - Observation

    /// The value of `fetch` now and after every committed change to the rows it read,
    /// without repeats. Only the newest value is kept for a slow consumer. The stream ends
    /// when its consumer drops it, or when the database can no longer be read.
    func observe<Value: Sendable & Equatable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncStream<Value> {
        let observation = ValueObservation.tracking(fetch).removeDuplicates()
        let writer = writer
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    for try await value in observation.values(in: writer) {
                        continuation.yield(value)
                    }
                } catch {
                    // A read failed or the task was canceled: the stream just ends.
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Errors

    static func storageError(_ error: any Error) -> StorageError {
        switch error {
        case let error as StorageError:
            return error
        case let error as DatabaseError:
            switch error.extendedResultCode {
            case .SQLITE_CONSTRAINT_PRIMARYKEY, .SQLITE_CONSTRAINT_UNIQUE: return .duplicate
            // Every foreign key of the schema points at `book`, except downloadVoice.downloadID
            // (`download`): its writers check the download row in the same transaction.
            case .SQLITE_CONSTRAINT_FOREIGNKEY: return .unknownBook
            default: return .database(code: error.extendedResultCode.rawValue)
            }
        case is CancellationError:
            return .canceled
        case is EncodingError:
            return .invalidValue
        case is DecodingError:
            return .corruptRow
        default:
            return .database(code: ResultCode.SQLITE_ERROR.rawValue)
        }
    }
}
