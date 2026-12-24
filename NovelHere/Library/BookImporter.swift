import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningContracts
import Observation
import SwiftUI

/// Every book import (PLAN 2, 4.1-4.3), from the library's file picker and from "Open in"
/// (`AppModel.importBook(at:)`): one file after another, with the stage and chapter count
/// the library shows while it works, a duplicate opening the book already on the shelf, a
/// TXT file whose encoding could not be told held for the user to pick one, and a new book
/// that looks like an updated file of one on the shelf offered to replace it (PLAN 2:
/// "re-import of an updated file keeps position and audio"). Failures, and the books of
/// several files that were on the shelf already, are shown together once the files are
/// done. The library shows all of it; `AppModel` owns the one instance.
@Observable
final class BookImporter {
    /// The file being imported, or the book being updated, and how far it is.
    struct Status: Equatable {
        var fileName: String
        var fileNumber: Int
        var fileCount: Int
        var progress: ImportProgress
        /// An earlier book takes a new file (`ReplacementQuestion`); `fileName` is its title.
        var isReplacing = false
    }

    /// A file that could not be imported, or a book that could not be updated.
    struct Failure {
        var fileName: String
        /// The shared wording (`BookImportFailure.message`).
        var message: String
    }

    /// A TXT file waiting for the user to pick its encoding (`BookImportFailure.encodingUndetermined`).
    struct EncodingQuestion {
        var url: URL
        var fileName: String
        /// The file is the system's copy in the app's Inbox, removed once the question is
        /// answered or dismissed.
        var removesFile: Bool
    }

    /// A book just imported that has the format, title and author of one already on the
    /// shelf (`NovelHereServices.earlierVersion`): the user replaces the earlier book, which
    /// keeps its positions and stored audio, or keeps both.
    struct ReplacementQuestion {
        var older: BookRecord
        var newer: BookRecord
        /// The TXT encoding the user picked for the new file, if they did.
        var encoding: String.Encoding?
    }

    private struct FileJob {
        var url: URL
        var encoding: String.Encoding?
        /// The file is the only one chosen: a duplicate of it opens the book.
        var opensDuplicate: Bool
        /// The file is the system's copy in the app's Inbox ("Open in", Info.plist: not
        /// opened in place): removed once imported, as the library keeps a copy of its own.
        var removesFile: Bool
    }

    private enum Job {
        case file(FileJob)
        case replacement(ReplacementQuestion)
    }

    /// Changes with every converted chapter: only the progress row reads it.
    private(set) var status: Status?
    /// A file is being imported (or a book updated): changes only when the queue starts and
    /// ends, so the library does not follow the progress.
    private(set) var isRunning = false
    /// The files that could not be imported, once all chosen files are done; the library
    /// shows them in one alert and empties this.
    var failures: [Failure] = []
    /// The books on the shelf that some of several chosen files are already, once all are
    /// done: in the same alert, which empties this too. A single file's opens instead.
    var duplicates: [BookRecord] = []
    /// One question at a time: a second such file while one is asked about is a failure,
    /// whose message says to choose an encoding and import it again.
    var encodingQuestion: EncodingQuestion?
    /// One at a time too: a second such book while one is asked about stays a book of its
    /// own.
    var replacementQuestion: ReplacementQuestion?

    @ObservationIgnored private var queue: [Job] = []
    /// The file being imported.
    @ObservationIgnored private var current: URL?
    @ObservationIgnored private var batch = (done: 0, count: 0)
    @ObservationIgnored private var batchFailures: [Failure] = []
    @ObservationIgnored private var batchDuplicates: [BookRecord] = []
    /// Works through the queue until it is empty; files queued meanwhile join it.
    @ObservationIgnored private var runner: Task<Void, Never>?

    /// Imports the files, after any being imported; returns once the queue is done.
    /// - Parameter removingAfterward: the files are copies in the app's Inbox.
    func importFiles(_ urls: [URL], into model: AppModel, removingAfterward: Bool = false) async {
        let opensDuplicate = urls.count == 1
        await enqueue(
            urls.map {
                .file(FileJob(url: $0, encoding: nil, opensDuplicate: opensDuplicate, removesFile: removingAfterward))
            },
            into: model)
    }

    /// Imports the held TXT file again with the encoding the user picked.
    func importAgain(_ question: EncodingQuestion, encoding: String.Encoding, into model: AppModel) {
        let job = FileJob(url: question.url, encoding: encoding, opensDuplicate: true, removesFile: question.removesFile)
        Task { await enqueue([.file(job)], into: model) }
    }

    /// The encoding question was dismissed: the held file is not imported.
    func discard(_ question: EncodingQuestion) {
        if question.removesFile { try? FileManager.default.removeItem(at: question.url) }
    }

    /// The earlier book takes the new book's file, and the new book goes.
    func replace(_ question: ReplacementQuestion, into model: AppModel) {
        Task { await enqueue([.replacement(question)], into: model) }
    }

    /// The files the importer still needs: queued, being imported, or held for their
    /// encoding.
    var heldFiles: [URL] {
        let queued = queue.compactMap { job -> URL? in
            if case .file(let file) = job { return file.url }
            return nil
        }
        return queued + [current, encodingQuestion?.url].compactMap(\.self)
    }

    private func enqueue(_ jobs: [Job], into model: AppModel) async {
        let wasIdle = runner == nil
        queue += jobs
        if wasIdle { batch = (0, 0) }
        batch.count += jobs.count
        if wasIdle { runner = Task { await run(model) } }
        await runner?.value
    }

    private func run(_ model: AppModel) async {
        while !queue.isEmpty {
            let job = queue.removeFirst()
            batch.done += 1
            switch job {
            case .file(let file): await perform(file, number: batch.done, model: model)
            case .replacement(let question): await perform(question, number: batch.done, model: model)
            }
        }
        status = nil
        isRunning = false
        failures += batchFailures
        batchFailures = []
        duplicates += batchDuplicates
        batchDuplicates = []
        runner = nil
    }

    /// The alert's message. Failures come in the shared wording, one line each when there are
    /// several (the title names a single one's file); then the books already on the shelf, by
    /// their titles there, each once. With no failure the title says what they are.
    static func message(failures: [Failure], duplicates: [BookRecord]) -> String {
        var lines = failures.count == 1
            ? failures.map(\.message)
            : failures.map { String(localized: "“\($0.fileName)”: \($0.message)") }
        if !duplicates.isEmpty {
            var seen: Set<String> = []
            let titles = duplicates.filter { seen.insert($0.id).inserted }
                .map { String(localized: "“\($0.metadata.title)”", comment: "A book's title in a list of titles, in quotation marks.") }
                .formatted(.list(type: .and))
            lines.append(failures.isEmpty
                ? titles
                : String(localized: "Already in your library: \(titles)", comment: "Last line of the alert about files that could not be imported: the chosen files that are books already on the shelf; a list of their titles in quotation marks."))
        }
        return lines.joined(separator: "\n")
    }

    private func perform(_ job: FileJob, number: Int, model: AppModel) async {
        let fileName = job.url.lastPathComponent
        show(Status(
            fileName: fileName, fileNumber: number, fileCount: batch.count, progress: ImportProgress(stage: .reading)))
        let progress = following()
        let isScoped = job.url.startAccessingSecurityScopedResource()
        var isHeld = false
        current = job.url
        defer {
            current = nil
            if isScoped { job.url.stopAccessingSecurityScopedResource() }
            if job.removesFile, !isHeld { try? FileManager.default.removeItem(at: job.url) }
        }
        do throws(BookImportFailure) {
            let result = try await model.services.importBook(
                from: job.url, options: BookImportOptions(txtEncoding: job.encoding), progress: progress.report)
            if case .imported(let book, _) = result {
                // The progress row goes and a row comes in the list, away from VoiceOver's focus.
                AccessibilityNotification.Announcement(String(
                    localized: "Imported “\(book.metadata.title)”",
                    comment: "VoiceOver announcement when a book was imported; the book's title.")).post()
            }
            switch result {
            case .duplicate(let book) where job.opensDuplicate:
                await model.openReader(bookID: book.id)
            case .duplicate(let book):
                batchDuplicates.append(book)
            case .imported(let book, _) where replacementQuestion == nil:
                if let older = await model.services.earlierVersion(of: book) {
                    replacementQuestion = ReplacementQuestion(older: older, newer: book, encoding: job.encoding)
                }
            default:
                break
            }
        } catch .scannedPDF(let pages) {
            do {
                let canPresent = encodingQuestion == nil && replacementQuestion == nil && failures.isEmpty && duplicates.isEmpty
                try await model.scans.offer(job.url, pages: pages, present: canPresent)
            } catch {
                batchFailures.append(Failure(fileName: fileName, message: BookImportFailure.storage.message))
            }
        } catch .encodingUndetermined where job.encoding == nil && encodingQuestion == nil {
            encodingQuestion = EncodingQuestion(url: job.url, fileName: fileName, removesFile: job.removesFile)
            isHeld = true
        } catch {
            batchFailures.append(Failure(fileName: fileName, message: error.message))
        }
        await progress.end()
    }

    private func perform(_ question: ReplacementQuestion, number: Int, model: AppModel) async {
        let title = question.older.metadata.title
        show(Status(
            fileName: title, fileNumber: number, fileCount: batch.count, progress: ImportProgress(stage: .reading),
            isReplacing: true))
        let progress = following()
        do throws(BookReplacementFailure) {
            _ = try await model.services.replaceBook(
                id: question.older.id, withImported: question.newer,
                options: BookImportOptions(txtEncoding: question.encoding), progress: progress.report)
            AccessibilityNotification.Announcement(String(
                localized: "Updated “\(title)”",
                comment: "VoiceOver announcement when a book on the shelf took a new file (Replace); the book's title.")).post()
        } catch {
            batchFailures.append(Failure(fileName: title, message: error.message))
        }
        await progress.end()
    }

    private func show(_ status: Status) {
        self.status = status
        if !isRunning { isRunning = true }
    }

    /// The facade calls `report` from the importing task; only the newest counts. `end`
    /// returns once the last report is shown.
    private func following() -> (report: @Sendable (ImportProgress) -> Void, end: () async -> Void) {
        let (updates, continuation) = AsyncStream.makeStream(of: ImportProgress.self, bufferingPolicy: .bufferingNewest(1))
        let follower = Task { [weak self] in
            for await progress in updates { self?.status?.progress = progress }
        }
        return ({ continuation.yield($0) }, {
            continuation.finish()
            await follower.value
        })
    }
}
