import BookLibrary
import Combine
import CoreModel
import Listening
import ListeningShared
import Network
import SwiftUI
import TTSPlanning
import UIKit
import UserNotifications

/// Download for Offline (design-3 §3): how much listening time to download for a book, from
/// where, with which voice, what it costs, and what happens in the background. Download
/// starts it without playing anything and closes the sheet.
struct DownloadSheet: View {
    let bookID: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var sheet: DownloadSheetModel?
    /// The book's untitled chapters, for their names ("Part N" as the contents number them).
    @State private var untitled: UntitledParts?
    @FocusState private var isFieldFocused: Bool
    @State private var backgroundLines: [DownloadPlan.BackgroundLine] = []
    @State private var notificationsDenied = false
    @State private var isOnCellular = false
    @State private var isStarting = false
    @State private var failure: DownloadStartFailure?

    private enum Phase: Equatable {
        case loading
        case ready
        case unavailable(DownloadUnavailable)
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text("Download for Offline", comment: "Title of the Download sheet (design-3 §3)."))
                .navigationSubtitleIfAvailable(sheet.map { Text(verbatim: $0.plan.bookTitle) } ?? Text(verbatim: ""))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(isStarting)
        .task { await load() }
        .task { await followPath() }
        // Posted on a global queue: delivered on the main one, where SwiftUI expects it.
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            Task { await refreshBackgroundLines() }
        }
        // Back from Settings (the footer's Open Settings): notifications may be allowed now.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshNotificationsDenied() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)) { _ in
            Task { await refreshBackgroundLines() }
        }
        .alert(
            Text("Couldn't Start the Download", comment: "Alert title when Download could not start (design-3 §3.7)."),
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }), presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(message(failure))
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            DelayedProgressView()
        case .unavailable(let reason):
            unavailable(reason)
                // Back from Server Voices or Privacy (its own links): with a usable server
                // voice now, the plan is read again and the form shows.
                .onAppear {
                    if reason == .noCloudVoice || reason == .noConsent, model.canUseCloudVoice { Task { await load() } }
                }
        case .ready:
            if let sheet { form(sheet) }
        }
    }

    private func form(_ sheet: DownloadSheetModel) -> some View {
        Form {
            DownloadDurationSection(model: sheet, isFieldFocused: $isFieldFocused)
            rangeSection(sheet)
            DownloadEstimateSection(estimate: sheet.estimate, plan: sheet.plan, isValid: sheet.canDownload)
            cellularSection(sheet)
            awaySection(sheet)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { isFieldFocused = false }
            }
        }
    }

    /// Starts At, Ends Near and Voice, with the footer that says when the download plays.
    private func rangeSection(_ sheet: DownloadSheetModel) -> some View {
        Section {
            if sheet.plan.starts.count > 1 {
                Picker(selection: Binding(get: { sheet.start }, set: { sheet.start = $0 })) {
                    ForEach(sheet.plan.starts, id: \.kind) { start in
                        Text(DownloadText.startChoice(start.kind) + " · " + chapterName(start)).tag(start.kind)
                    }
                } label: {
                    Text("Starts At", comment: "Download sheet: where the download starts (design-3 §3.3).")
                }
                .pickerStyle(.menu)
            } else if let start = sheet.chosenStart {
                LabeledContent {
                    Text(chapterName(start))
                } label: {
                    Text("Starts At", comment: "Download sheet: where the download starts (design-3 §3.3).")
                    Text(DownloadText.startKind(start.kind))
                }
            }
            LabeledContent {
                Text(sheet.estimate.map { DownloadText.chapterName($0.endChapterTitle, index: $0.range.end.chapterIndex, untitled: untitled) } ?? "–")
            } label: {
                Text("Ends Near", comment: "Download sheet: the chapter the download ends in (design-3 §3.1).")
            }
            LabeledContent {
                Text(DownloadText.voiceAndSpeed(
                    name: sheet.plan.voice.displayName, speed: sheet.plan.speed, isFixedSpeed: sheet.plan.voice.isFixedSpeed))
            } label: {
                Text("Voice")
            }
        } header: {
            Text("What's Downloaded", comment: "Download sheet: the section with where the download starts and ends and its voice (design-3 §3.1).")
        } footer: {
            Text(DownloadText.voiceFooter(
                downloadsFirst: sheet.plan.playFirstOrder.playsDownloadsFirst,
                isOnDeviceVoiceChosen: sheet.plan.isOnDeviceVoiceChosen,
                voiceName: sheet.plan.voice.displayName))
        }
    }

    private func cellularSection(_ sheet: DownloadSheetModel) -> some View {
        Section {
            Toggle(isOn: Binding(get: { sheet.allowsCellular }, set: { sheet.allowsCellular = $0 })) {
                Text("Use Cellular Data", comment: "Download sheet: the download may use cellular data; the last choice, on the first time (decision 35).")
            }
        } footer: {
            Text(cellularFooter)
        }
    }

    private var cellularFooter: String {
        let base = String(localized: "Otherwise the download waits for Wi-Fi.", comment: "Download sheet: footer of Use Cellular Data (design-3 §3.6).")
        guard isOnCellular else { return base }
        return DownloadText.sentences([base, String(localized: "You're on cellular data now.", comment: "Download sheet: added to the Use Cellular Data footer while the network is cellular (design-3 §3.6).")])
    }

    private func awaySection(_ sheet: DownloadSheetModel) -> some View {
        Section {
            Toggle(isOn: Binding(get: { sheet.notify }, set: { sheet.notify = $0 })) {
                Text("Notify Me", comment: "Download sheet: notifications when a download finishes or pauses (design-3 §5.7); the same setting as Download Notifications.")
            }
        } header: {
            Text("While You're Away", comment: "Download sheet: the section on what happens after you leave NovelHere (design-3 §3.1).")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(awayFooter(notify: sheet.notify))
                ForEach(backgroundLines, id: \.self) { line in
                    Text(DownloadText.backgroundLine(line))
                    if line == .refreshOff { openSettingsButton(UIApplication.openSettingsURLString) }
                }
                if sheet.notify && notificationsDenied {
                    Text("Notifications are off for NovelHere in Settings.", comment: "Download sheet: footer of Notify Me when notifications are denied (design-3 §3.7).")
                    openSettingsButton(UIApplication.openNotificationSettingsURLString)
                }
            }
        }
    }

    private func awayFooter(notify: Bool) -> String {
        // "About 20 seconds" is the core's background soft limit (design-3 §5.4:
        // `DownloadRunner.Limits.soft`, `DownloadTuning.backgroundSoftLimitSeconds`).
        let away = String(
            localized: "NovelHere keeps downloading after you leave the app. If no audio arrives for about 20 seconds, for example with no internet or a busy service, the download pauses until you open NovelHere again.",
            comment: "Download sheet: footer of While You're Away (design-3 §3.1, §5.4).")
        guard notify else { return away }
        return DownloadText.sentences([away, String(localized: "NovelHere tells you when a download finishes or pauses.", comment: "Download sheet: added to the While You're Away footer while Notify Me is on (design-3 §5.7).")])
    }

    /// A footnote-sized link with a full-height (44-point) hit region.
    private func openSettingsButton(_ url: String) -> some View {
        Button {
            if let url = URL(string: url) { UIApplication.shared.open(url) }
        } label: {
            Text("Open Settings")
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .font(.footnote)
    }

    private func chapterName(_ start: DownloadPlan.Start) -> String {
        DownloadText.chapterName(start.chapterTitle, index: start.position.chapterIndex, untitled: untitled)
    }

    @ViewBuilder
    private func unavailable(_ reason: DownloadUnavailable) -> some View {
        switch reason {
        case .noCloudVoice:
            ContentUnavailableView {
                Label {
                    Text("No Server Voice", comment: "Download sheet: no cloud voice is set up (design-3 §3.4).")
                } icon: {
                    Image(systemName: "waveform")
                }
            } description: {
                Text("Downloading needs a server voice. Add one in Server Voices.", comment: "Download sheet: no cloud voice is set up (design-3 §3.4).")
            } actions: {
                NavigationLink("Server Voices") { ConfigListView() }
                    .buttonStyle(.borderedProminent)
            }
        case .noConsent:
            ContentUnavailableView {
                Label {
                    Text("Server Voices Are Off", comment: "Download sheet: cloud consent was not given (design-3 §3.4).")
                } icon: {
                    Image(systemName: "hand.raised")
                }
            } description: {
                Text("Turn on server voices in Privacy to download audio.", comment: "Download sheet: cloud consent was not given (design-3 §3.4).")
            } actions: {
                NavigationLink("Privacy") { PrivacySettingsView() }
                    .buttonStyle(.borderedProminent)
            }
        case .nothingLeft:
            ContentUnavailableView {
                Label {
                    Text("Nothing Left to Download", comment: "Download sheet: the start is at the end of the book (design-3 §3.3).")
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            } description: {
                Text("You're at the end of the book.", comment: "Download sheet: the start is at the end of the book (design-3 §3.3).")
            }
        case .bookUnavailable:
            ContentUnavailableView {
                Label {
                    Text("Couldn't Open the Book", comment: "Download sheet: the book is gone or its text can't be read.")
                } icon: {
                    Image(systemName: "book.closed")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // The system's Cancel (an xmark in the bar) leaves the title room for "Download for
        // Offline", which a "Cancel" capsule cut to "Download for Of…" (review, 2026-11-30).
        ToolbarItem(placement: .cancellationAction) {
            CancelButton { dismiss() }
                .disabled(isStarting)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button {
                download()
            } label: {
                Text("Download", comment: "Download sheet: the button that starts the download (design-3 §3.7).")
            }
            .disabled(sheet?.canDownload != true || phase != .ready || isStarting)
        }
    }

    // MARK: - Actions

    private func load() async {
        let services = model.services
        switch await services.downloadPlan(bookID: bookID) {
        case .ready(let plan):
            untitled = try? await services.library.outline(bookID: bookID).untitledParts
            let sheet = DownloadSheetModel(
                plan: plan, notify: model.settings.downloadNotifications,
                estimator: { plan, start, hours, exact in
                    await services.downloadEstimate(plan, start: start, hours: hours, exact: exact)
                })
            self.sheet = sheet
            backgroundLines = plan.backgroundLines
            phase = .ready
            sheet.valueChanged()
            await refreshNotificationsDenied()
        case .unavailable(let reason):
            phase = .unavailable(reason)
        }
    }

    /// Download (design-3 §3.7): ends editing, reads the typed text again, starts the
    /// download and closes the sheet; nothing plays. Notification permission is asked here
    /// the first time, with Notify Me on.
    private func download() {
        isFieldFocused = false
        guard let sheet, let request = sheet.request() else { return }
        isStarting = true
        let services = model.services
        Task {
            do throws(DownloadStartFailure) {
                try await services.startDownload(
                    sheet.plan, start: request.start, hours: request.hours, allowsCellular: request.allowsCellular,
                    notify: request.notify)
                dismiss()
            } catch {
                failure = error
                isStarting = false
            }
        }
    }

    private func refreshNotificationsDenied() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsDenied = settings.authorizationStatus == .denied
    }

    private func refreshBackgroundLines() async {
        guard phase == .ready else { return }
        backgroundLines = await model.services.backgroundAvailability().downloadLines
    }

    /// Whether the network is cellular now (the Use Cellular Data footer), and the background
    /// lines again on each change of path, which may turn Low Data Mode on or off.
    private func followPath() async {
        let monitor = NWPathMonitor()
        let paths = AsyncStream<Bool> { continuation in
            monitor.pathUpdateHandler = { path in continuation.yield(path.isExpensive) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.chriszhong.NovelHere.downloadSheetPath"))
        }
        for await expensive in paths {
            isOnCellular = expensive
            await refreshBackgroundLines()
        }
    }

    private func message(_ failure: DownloadStartFailure) -> String {
        switch failure {
        case .nothingLeft:
            String(localized: "You're at the end of the book.", comment: "Download sheet: the start is at the end of the book (design-3 §3.3).")
        case .storage:
            String(localized: "NovelHere couldn't save the download. Make room on this iPhone, then try again.", comment: "Alert message when the download's records could not be written (design-3 §4.4).")
        }
    }
}
