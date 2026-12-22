import Foundation
import ListeningContracts

/// Bringing the index and the files back in step (PLAN 11): at launch, and whenever a read
/// fails.
extension AudioStore {
    /// Compares every row with its file and every file with its row.
    ///
    /// - A `.complete` row whose file is missing, empty or not of the row's size: the row
    ///   is removed, then the file.
    /// - A `.partial` row with bytes under its partial name, or under its final name (the
    ///   process ended between the rename and the index update): a leftover. It is handed
    ///   back as a sealed sink and is never completed from its row.
    /// - A `.partial` row with no byte under either name: removed.
    /// - An `.unusable` row has no file and is left alone. A file under its name is a file
    ///   no row stands for.
    /// - A file that no row stands for, whatever its name: deleted. Empty directories go.
    /// - A piece whose sink is open in this process is not looked at.
    ///
    /// Only facts remove something: a file that cannot be examined (no permission, data
    /// still protected) keeps its row. Reads `summaries`, and a full record only for a
    /// leftover. The app calls this once at launch, before anything is planned, and hands
    /// `Reconciliation.stored` to the launch's `applyRetention`; the store calls it itself
    /// after a failed read. Leftovers that are still not settled are returned again by
    /// every call.
    @discardableResult
    public func reconcile() throws(AudioStoreError) -> Reconciliation {
        do {
            try prepareRoot()
        } catch {
            throw .io(code: error.code)
        }
        let rows: [PieceSummary]
        do {
            rows = try index.summaries(bookID: nil)
        } catch {
            throw .index
        }

        // Relative paths that stay whatever the pass finds.
        var kept: Set<String> = []
        for piece in open.values {
            kept.insert(piece.record.fileName)
            kept.insert(AudioLayout.partialName(piece.record.fileName))
        }
        var doomed: [PieceSummary] = []
        var found = 0
        for row in rows where open[row.id] == nil && row.state != .unusable {
            guard AudioLayout.isInsideRoot(row.fileName) else {
                doomed.append(row)
                continue
            }
            switch row.state {
            case .complete:
                let status = files.status(of: path(row.fileName))
                if (status == .file(size: row.byteCount) && row.byteCount > 0) || status == .unknown {
                    kept.insert(row.fileName)
                } else {
                    doomed.append(row)
                }
            case .partial:
                switch adoptLeftover(row) {
                case .adopted(let name):
                    kept.insert(name)
                    found += 1
                case .undecided:
                    kept.insert(row.fileName)
                    kept.insert(AudioLayout.partialName(row.fileName))
                case .nothingThere:
                    doomed.append(row)
                }
            case .unusable:
                break
            }
        }

        var removedRows = 0
        var removedIDs: Set<UUID> = []
        if !doomed.isEmpty {
            do {
                try index.remove(ids: doomed.map(\.id))
                removedRows = doomed.count
                removedIDs = Set(doomed.map(\.id))
                for row in doomed { dismissReaders(of: row.id) }
            } catch {
                // The rows are still there, so their files are not orphans.
                for row in doomed where AudioLayout.isInsideRoot(row.fileName) {
                    kept.insert(row.fileName)
                    kept.insert(AudioLayout.partialName(row.fileName))
                }
            }
        }

        var sweep = Sweep()
        removeOrphans(in: "", keeping: kept, sweep: &sweep)

        note(.reconciled, count: removedRows + sweep.files, bytes: sweep.bytes)
        if found > 0 { note(.leftoversFound, count: found) }
        return Reconciliation(
            leftovers: pendingLeftovers(), removedRows: removedRows, removedFiles: sweep.files, freedBytes: sweep.bytes,
            stored: rows.filter { $0.state == .complete && open[$0.id] == nil && !removedIDs.contains($0.id) })
    }

    private enum Adoption {
        /// Registered as an open piece; its bytes are under this name.
        case adopted(String)
        /// Something is there but cannot be examined or opened now: left for a later pass.
        case undecided
        case nothingThere
    }

    /// Takes a `.partial` row whose process is gone under this store's care, if it has
    /// bytes. The partial name is looked at first: a file under the final name is a
    /// leftover only because no partial file says otherwise.
    private func adoptLeftover(_ row: PieceSummary) -> Adoption {
        var isUndecided = false
        for (name, isRenamed) in [(AudioLayout.partialName(row.fileName), false), (row.fileName, true)] {
            switch files.status(of: path(name)) {
            case .file(let size) where size > 0:
                guard let record = try? index.record(id: row.id), record.state == .partial,
                      let descriptor = try? files.open(path(name), writable: true) else { return .undecided }
                let file = makeFile(descriptor: descriptor, length: size, hasEnded: true)
                open[row.id] = OpenPiece(record: record, file: file, isRenamed: isRenamed, isLeftover: true)
                return .adopted(name)
            case .unknown:
                isUndecided = true
            default:
                break
            }
        }
        return isUndecided ? .undecided : .nothingThere
    }

    private func pendingLeftovers() -> [Leftover] {
        open.values
            .filter(\.isLeftover)
            .sorted { first, second in
                let (a, b) = (first.record.piece, second.record.piece)
                return (a.bookID, a.chapterIndex, a.utf16Range.lowerBound, a.createdAt, a.id.uuidString)
                    < (b.bookID, b.chapterIndex, b.utf16Range.lowerBound, b.createdAt, b.id.uuidString)
            }
            .map { Leftover(record: $0.record, sink: StoreSink(pieceID: $0.record.id, file: $0.file, store: self)) }
    }

    private struct Sweep {
        var files = 0
        var bytes: Int64 = 0
    }

    /// Deletes everything under `directory` (relative to the root) that is not in `kept`,
    /// and the directories that are empty afterward.
    private func removeOrphans(in directory: String, keeping kept: Set<String>, sweep: inout Sweep) {
        for entry in files.entries(of: path(directory)) {
            let name = directory.isEmpty ? entry : directory + "/" + entry
            // Nearly every file at a launch, each examined already (`reconcile`).
            guard !kept.contains(name) else { continue }
            switch files.status(of: path(name)) {
            case .directory:
                removeOrphans(in: name, keeping: kept, sweep: &sweep)
                files.removeIfEmpty(path(name))
            case .file(let size):
                guard (try? files.unlink(path(name))) != nil else { continue }
                sweep.files += 1
                sweep.bytes += Int64(size)
            case .other:
                guard (try? files.unlink(path(name))) != nil else { continue }
                sweep.files += 1
            case .missing, .unknown:
                break
            }
        }
    }
}
