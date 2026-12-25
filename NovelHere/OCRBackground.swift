import BackgroundTasks
import Foundation
import UIKit
import ListeningContracts

/// Background execution for one checkpointed OCR import. The recognition request must
/// use CPU compute devices: background GPU/Neural Engine access needs separately signed
/// capabilities (including Background Inference on iOS 27). No such capability is assumed.
/// Persistence and resuming after relaunch belong to the import coordinator.
@MainActor
final class OCRBackground {
    private static var registeredIdentifier: String?
    private static weak var current: OCRBackground?

    var report: ((LifecycleDiagnostic) -> Void)?
    private var onExpiration: (@MainActor () -> Void)?
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var running = false
    private var generation = UUID()
    private var title = ""
    private var completed = 0
    private var total = 1
    // Store as BGTask so the adapter itself remains available before iOS 26.
    private var task: BGTask?
    private var identifier: String?

    init() {}

    /// Prepares the first registration at launch; continued-processing registrations
    /// are also permitted later, so subsequent imports each receive a unique identifier.
    /// A cold launch resumes saved work through the import coordinator.
    static func register() {
        guard #available(iOS 26, *), registeredIdentifier == nil else { return }
        let identifier = "\(Bundle.main.bundleIdentifier ?? "com.chriszhong.NovelHere").ocr.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier, using: .main
        ) { task in
            MainActor.assumeIsolated {
                guard let owner = current, owner.running, owner.identifier == identifier,
                      let continued = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                owner.attach(continued)
            }
        }
        if registered { registeredIdentifier = identifier }
    }

    /// Call only after the person's confirmation or Resume tap, never on relaunch alone.
    func start(title: String, onExpiration: @escaping @MainActor () -> Void) {
        if running {
            self.onExpiration = onExpiration
            return
        }
        Self.current?.finish(success: false)
        Self.current = self
        running = true
        generation = UUID()
        self.title = title
        self.onExpiration = onExpiration
        completed = 0
        total = 1
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "OCR import") { [weak self] in
            MainActor.assumeIsolated { self?.expire() }
        }
        guard #available(iOS 26, *) else { return }
        Self.register()
        guard let identifier = Self.registeredIdentifier else {
            report?(.init(.ocrDenied))
            return
        }
        report?(.init(.ocrRequested))
        Self.registeredIdentifier = nil
        self.identifier = identifier
        let request = BGContinuedProcessingTaskRequest(
            identifier: identifier, title: cardTitle, subtitle: subtitle)
        // The import continues in the foreground if immediate background time is denied.
        // Avoid a queued request outliving the current import or a later Resume tap.
        request.strategy = .fail
        let submissionGeneration = generation
        Task { [weak self] in
            do {
                if #available(iOS 27, *) {
                    try await BGTaskScheduler.shared.submitTaskRequest(request)
                } else {
                    try BGTaskScheduler.shared.submit(request)
                }
                guard let self, self.running, self.generation == submissionGeneration else {
                    BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
                    return
                }
            } catch {
                guard let self, self.running, self.generation == submissionGeneration else { return }
                self.report?(.init(.ocrDenied, code: (error as NSError).code))
                // Foreground OCR remains usable. UIKit's finite background lease below
                // checkpoints and pauses it if the app leaves without continued time.
            }
        }
    }

    func update(completed: Int, total: Int) {
        self.total = max(1, total)
        self.completed = min(max(0, completed), self.total)
        guard #available(iOS 26, *), let task = task as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = Int64(self.total)
        task.progress.completedUnitCount = Int64(self.completed)
        task.updateTitle(cardTitle, subtitle: subtitle)
    }

    func finish(success: Bool) {
        running = false
        onExpiration = nil
        if #available(iOS 26, *), let identifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        identifier = nil
        if #available(iOS 26, *), success, let task = task as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = task.progress.totalUnitCount
        }
        task?.setTaskCompleted(success: success)
        report = nil
        task = nil
        endBackgroundLease()
        if Self.current === self { Self.current = nil }
    }

    @available(iOS 26, *)
    private func attach(_ continued: BGContinuedProcessingTask) {
        report?(.init(.ocrAttached))
        task = continued
        let attachedGeneration = generation
        continued.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == attachedGeneration else { return }
                self.expire()
            }
        }
        update(completed: completed, total: total)
        endBackgroundLease()
    }

    private func expire() {
        guard running else { return }
        report?(.init(.ocrExpired, code: completed))
        if #available(iOS 26, *), let continued = task as? BGContinuedProcessingTask {
            continued.updateTitle(String(localized: "Recognition paused. Open NovelHere to resume."), subtitle: subtitle)
        }
        let callback = onExpiration
        finish(success: false)
        callback?()
    }

    private func endBackgroundLease() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    private var cardTitle: String {
        String(localized: "Recognizing Text in “\(title)”", comment: "OCR continued-processing system card title; the book title.")
    }

    private var subtitle: String {
        String(localized: "\(completed) of \(total) pages recognized", comment: "OCR continued-processing system card subtitle; completed pages and total pages.")
    }
}
