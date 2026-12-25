import CoreModel
import ListeningContracts
import PDFImport
import BookLibrary
import Foundation
import Listening
import Observation
import SwiftUI

/// Keep expensive previews off the main actor. A language change or a dismissal
/// must wait for the previous Vision call to stop before reclaiming its files.
actor ScanPreviewWorker {
    func preview(_ job: ScanImport, language: String?, page: Int?) throws -> OCRPreviewData {
        let result = try job.preview(language: language, pageIndex: page)
        return OCRPreviewData(image: result.image, text: result.text, pageIndex: result.pageIndex, pageCount: result.pageCount)
    }

    func discard(_ job: ScanImport) async { await job.discard() }
}

@Observable
final class ScanCoordinator {
    let worker = ScanPreviewWorker()
    private let root = URL.applicationSupportDirectory.appendingPathComponent("ScanImports", isDirectory: true)
    private let background = OCRBackground()
    private(set) var preview: ScanImport?
    private(set) var waiting: [ScanImport] = []
    private(set) var pending: [ScanImport] = []
    private(set) var active: ScanImport?
    private(set) var progress = ImportProgress(stage: .reading)
    private(set) var errors: [URL: String] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var discarded = false
    private(set) var automatic = false
    private(set) var denied = false
    @ObservationIgnored private var resumeAfterDrain = false

    var hasJobs: Bool { !waiting.isEmpty || !pending.isEmpty || active != nil }

    func offer(_ url: URL, pages: IndexSet, present: Bool) async throws {
        let job = try await ScanImport.prepare(from: url, in: root, textlessPages: pages)
        waiting.append(job)
        if present, active == nil, preview == nil, waiting.count == 1 { preview = job }
    }

    func show(_ job: ScanImport) {
        guard active == nil else { return }
        preview = job
    }

    func dismissPreview() {
        if let preview { cancel(preview) }
    }

    func confirm(_ job: ScanImport, language: String?, nativeOnly: Bool = false, into model: AppModel) {
        guard preview?.id == job.id, active == nil else { return }
        preview = nil
        do {
            let confirmed = try job.confirmed(language: language, nativeOnly: nativeOnly)
            waiting.removeAll { $0.id == job.id }
            run(confirmed, into: model, userInitiated: true)
        } catch {
            errors[job.id] = BookImportFailure.storage.message
        }
    }

    /// Run before publishing the services, so cleanup never races an incoming Open In URL.
    func restore() {
        pending = ScanImport.recover(in: root)
    }

    func enteredBackground() {
        // Only a confirmation or a Resume tap can request continued processing.
        if automatic { task?.cancel() }
    }

    func becameActive(into model: AppModel) {
        // Vision may still be finishing the page that was in flight at expiration.
        if task?.isCancelled == true { resumeAfterDrain = true }
        resumeIfNeeded(into: model)
    }

    func resumeIfNeeded(into model: AppModel) {
        guard !model.isInBackground, active == nil, preview == nil,
              let next = pending.first(where: { errors[$0.id] == nil }) else { return }
        run(next, into: model, userInitiated: false)
    }

    func cancel(_ job: ScanImport) {
        job.forgetConfirmation()
        if active?.id == job.id {
            discarded = true
            task?.cancel()
            return
        }
        if preview?.id == job.id { preview = nil }
        waiting.removeAll { $0.id == job.id }
        pending.removeAll { $0.id == job.id }
        errors[job.id] = nil
        Task { await worker.discard(job) }
    }

    /// A fresh tap can promote the running foreground job without restarting Vision.
    func continueInBackground(into model: AppModel) {
        guard let job = active, task?.isCancelled != true else { return }
        if denied { background.finish(success: false) }
        automatic = false
        denied = false
        background.report = { [weak self, weak model] event in
            model?.services.recordLifecycle(event)
            if event.event == .ocrDenied { self?.denied = true }
        }
        background.start(title: job.fileName) { [weak self] in self?.task?.cancel() }
        if case .recognizing(let done, let total) = progress.stage {
            background.update(completed: done, total: total)
        }
    }

    func run(_ job: ScanImport, into model: AppModel, userInitiated: Bool) {
        guard active == nil else { return }
        active = job
        pending.removeAll { $0.id == job.id }
        errors[job.id] = nil
        progress = ImportProgress(stage: .reading)
        discarded = false
        denied = false
        automatic = !userInitiated
        resumeAfterDrain = false
        if userInitiated && !job.nativeOnly {
            continueInBackground(into: model)
        } else if !job.nativeOnly {
            model.services.recordLifecycle(.init(.ocrForegroundResume))
        }
        task = Task {
            let result: Result<ImportResult, BookImportFailure>
            let (updates, continuation) = AsyncStream.makeStream(
                of: ImportProgress.self, bufferingPolicy: .bufferingNewest(1))
            let follower = Task {
                for await value in updates {
                    progress = value
                    if case .recognizing(let done, let total) = value.stage {
                        background.update(completed: done, total: total)
                    }
                }
            }
            do throws(BookImportFailure) {
                result = .success(try await model.services.importBook(from: job.source, options: job.options) {
                    continuation.yield($0)
                })
            } catch {
                result = .failure(error)
            }
            continuation.finish()
            await follower.value
            switch result {
            case .success(let imported):
                if !job.nativeOnly { model.services.recordLifecycle(.init(.ocrCompleted)) }
                background.finish(success: true)
                await job.discard()
                if case .duplicate(let book) = imported {
                    model.bookImporter.duplicates.append(book)
                } else {
                    AccessibilityNotification.Announcement(String(localized: "Imported “\(imported.book.metadata.title)”")).post()
                }
            case .failure(let error):
                if !job.nativeOnly, error != .canceled { model.services.recordLifecycle(.init(.ocrFailed)) }
                background.finish(success: false)
                if discarded {
                    await job.discard()
                } else if error == .noText || error == .corrupt || error == .tooLong {
                    model.bookImporter.failures.append(.init(fileName: job.fileName, message: error.message))
                    await job.discard()
                } else {
                    pending.append(job)
                    if error != .canceled { errors[job.id] = error.message }
                }
            }
            active = nil
            task = nil
            // A system expiration can also mean the user stopped the progress card.
            // Leave a Resume button until the next foreground transition.
            if !Task.isCancelled || discarded || resumeAfterDrain { resumeIfNeeded(into: model) }
        }
    }
}

struct ScanRows: View {
    @Environment(AppModel.self) private var model
    private var scans: ScanCoordinator { model.scans }

    var body: some View {
        if let job = scans.active {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: job.fileName).font(.headline)
                if case .recognizing(let done, let total) = scans.progress.stage {
                    ProgressView(value: Double(done), total: Double(max(1, total)))
                    Text("\(done) of \(total) pages recognized").monospacedDigit()
                } else {
                    ProgressView {
                        if scans.progress.stage == .reading { Text("Reading the file…") }
                        else { Text("Saving to the library…") }
                    }
                }
                if !job.nativeOnly && (scans.automatic || scans.denied) {
                    if scans.denied {
                        Text("Background time unavailable. Keep the app open or try again.")
                            .font(.subheadline)
                    }
                    Button("Continue in Background") { scans.continueInBackground(into: model) }
                }
                Button("Cancel", role: .destructive) { scans.cancel(job) }
            }
            .buttonStyle(.borderless)
        }
        ForEach(scans.waiting) { job in
            row(job) { Button("Recognize Text") { scans.show(job) } }
        }
        ForEach(scans.pending) { job in
            row(job) { Button("Resume") { scans.run(job, into: model, userInitiated: true) } }
        }
    }

    private func row(_ job: ScanImport, @ViewBuilder action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: job.fileName).font(.headline)
            if let error = scans.errors[job.id] { Text(error).font(.subheadline) }
            HStack {
                action().disabled(scans.active != nil)
                Spacer()
                Button("Cancel", role: .destructive) { scans.cancel(job) }
            }
            .buttonStyle(.borderless)
        }
    }
}
