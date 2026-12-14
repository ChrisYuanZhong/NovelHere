import CoreText
import Foundation
import ListeningContracts
import Observation
import OSLog
import UIKit
import os

/// Apple's downloadable Chinese fonts in the reader (design-2 §5.4): each family's state,
/// a download on the user's tap with its progress, what it waits for when iOS holds it, and
/// Cancel, and at launch the activation of the reader's family, of every family NovelHere
/// made usable on this device before, and of any other of Apple's downloads already on the
/// device (decision 79). A family is on the device once this process can use it
/// (`UIFont.familyNames`, read again when the fonts change and when the app comes to the
/// foreground, or matched in this process). Nothing here depends on the kind of network
/// (decision 34); iOS itself downloads Apple's fonts over Wi-Fi only (decision 32).
///
/// iOS keeps a downloaded font for the whole device, but a process can use it only once it
/// matched it, so every new process (a relaunch, an update) matches again what it needs; for
/// an asset still on the device that takes about 0.15 s and no network. CoreText runs the
/// matches one after another, so the launch's own go one at a time behind the reader's
/// (`queue`): the reader's font and a tap never wait for more than the one under way.
@Observable
final class FontDownloader {
    /// A download that failed, for the font list's alert.
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let family: String
        let reason: FontDownloadFailure
    }

    /// The families this process can use, as `UIFont.familyNames` lists them.
    private(set) var registered: Set<String> = []
    /// Grows each time the families are read again: the font list sets its rows again.
    private(set) var generation = 0
    /// The downloads the font list shows, by family. A family not here is on the device or
    /// not downloaded.
    private(set) var downloads: [String: FontDownloadState] = [:]
    /// The families being made usable at launch, quietly (decision 79): they count as present
    /// (no download icon, no "Not Downloaded") until their match ends, or downloads.
    private(set) var activating: Set<String> = []
    /// What a shown download's row says besides its ring, by family.
    private(set) var activity: [String: FontDownloadActivity] = [:]
    /// The last download that failed while the font list could show it.
    var failure: Failure?
    /// Where each match's start and end go: the diagnostics log, once the facade launched.
    @ObservationIgnored var record: (FontDiagnostic) -> Void = { _ in }

    @ObservationIgnored let stallPolicy: FontStallPolicy
    @ObservationIgnored private let matcher: any FontMatching
    @ObservationIgnored private let familyNames: () -> [String]
    @ObservationIgnored private let resolves: (String) -> Bool
    @ObservationIgnored private let network: @Sendable () -> FontNetwork
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private let memory: FontMemory
    /// The Apple families NovelHere made usable on this device, kept across processes
    /// (decision 79): each family a match ended with on the device (a tap's, the launch's,
    /// the catalog probe's), and the families its download brings. iOS keeps the assets for
    /// the device; a new process matches them again at launch (`activateRemembered`). One iOS
    /// removed is forgotten.
    @ObservationIgnored private(set) var remembered: Set<String>
    /// The reader's family as last seen (decision 79): kept for the next launch, which
    /// matches its download before the other remembered ones.
    @ObservationIgnored private(set) var readerFamily: String?
    /// The families matched in this process: on the device even if the system's list
    /// names them otherwise.
    @ObservationIgnored private var matched: Set<String> = []
    /// The families the system listed when the process started.
    @ObservationIgnored private let usableAtStart: Set<String>
    /// The reader's family and those its download brings, while the launch makes it usable.
    @ObservationIgnored private var readerActivation: Set<String> = []
    @ObservationIgnored private var running: [String: Running] = [:]
    /// Who waits for a running match's end besides the one that started it: a tap during the
    /// launch's match, or the launch joining a tap's.
    @ObservationIgnored private var waiting: [String: [CheckedContinuation<MatchEnd?, Never>]] = [:]
    /// The running matches the font list shows (a tap's download; the launch's activation
    /// once it downloads, or once the user taps its row).
    @ObservationIgnored private var shown: Set<String> = []
    /// The running matches the user asked for: a failure shows the alert.
    @ObservationIgnored private var asked: Set<String> = []
    /// The launch's matches not started yet, in order (decision 79): the remembered
    /// downloads, the reader's first, then the catalog probe's. One runs at a time
    /// (`queueBusy`); the reader's activation and a tap start the one they need at once.
    @ObservationIgnored private var queue: [Queued] = []
    /// A match of the queue runs, in its turn.
    @ObservationIgnored private var queueBusy = false
    /// The queue's matches started and not ended, those started out of turn included.
    @ObservationIgnored private var queueRunning = 0
    @ObservationIgnored private var queueWaiters: [CheckedContinuation<Void, Never>] = []
    /// The downloads the launch matched or queued in this process (remembered, or
    /// probed): the catalog probe matches each download once.
    @ObservationIgnored private var known: Set<String> = []
    /// The catalog probe under way: its log line is written when its last match ends.
    @ObservationIgnored private var probe: ProbeRun?
    @ObservationIgnored private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Fonts")

    /// `resolves`: whether a family's face is in this process now, for the families a matched
    /// download brings that `UIFont.familyNames` may leave out.
    init(
        matcher: any FontMatching = CoreTextFontMatcher(),
        familyNames: @escaping () -> [String] = { UIFont.familyNames },
        resolves: @escaping (String) -> Bool = FontDownloader.resolves,
        network: @escaping @Sendable () -> FontNetwork = { FontPathMonitor.shared.network },
        notifications: NotificationCenter = .default,
        memory: FontMemory = .defaults(.standard),
        stallPolicy: FontStallPolicy = .standard
    ) {
        self.matcher = matcher
        self.familyNames = familyNames
        self.resolves = resolves
        self.network = network
        self.notifications = notifications
        self.memory = memory
        self.stallPolicy = stallPolicy
        let listed = Set(familyNames())
        registered = listed
        usableAtStart = listed
        remembered = memory.load()
        readerFamily = memory.loadReaderFamily()
        // Present until the launch matches them (decision 79): no download icon flashes, and
        // the reader's font reads no "Not Downloaded" meanwhile.
        activating = remembered.subtracting(registered)
        // Fonts that change outside the app, and on the way back to the foreground: it is
        // not documented that the notification comes for a download (research2-apple 1.6).
        let names = [
            Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String),
            UIApplication.willEnterForegroundNotification,
        ]
        observers = names.map { name in
            notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    deinit {
        for observer in observers { notifications.removeObserver(observer) }
    }

    /// The families matched in this process (on the device whatever `registered` says).
    var matchedFamilies: Set<String> { matched }

    /// UIKit can omit a usable family even after another app installed its asset.
    /// Check local faces only, without starting a download.
    func refreshForFontList() {
        refresh()
        for font in AppleChineseFonts.all where !isUsable(font.family) && resolves(font.family) {
            matched.insert(font.family)
        }
    }

    /// The family's state now.
    func state(of family: String) -> FontDownloadState {
        if isUsable(family) { return .onDevice }
        return downloads[family] ?? .notDownloaded
    }

    /// This process can use the family now. It reads no download's progress, so the
    /// reader's page, which asks in its body, is not drawn again as a download goes on: only
    /// when the families are read again (`refresh`, after each match).
    func isUsable(_ family: String) -> Bool {
        registered.contains(family) || matched.contains(family)
    }

    /// Whether the reader can use the family now, as the sheets say it: one being made
    /// usable at launch counts as available, so no word flashes; one of Apple's that is gone,
    /// STKaiti and STSong included, is "Not Downloaded" (decision 79); any other "Unavailable".
    func availability(of family: String) -> ReaderFontAvailability {
        if isUsable(family) || activating.contains(family) { return .available }
        return AppleChineseFonts.catalogFamily(for: family) == nil ? .unavailable : .notDownloaded
    }

    /// Reads the system's families again.
    func refresh() {
        registered = Set(familyNames())
        generation += 1
    }

    /// Downloads a family on the user's tap, on whatever network there is, showing its
    /// progress. True when it is on the device at the end; a failure is in `failure`, a
    /// cancel leaves no trace. A family the launch is matching already, or has queued
    /// (itself, or through its download), is shown from then on and may download: the tap
    /// starts a queued match at once and waits for that match's end (a family still on the
    /// device is just usable then, with no download). When that match had refused the
    /// download before the tap (the asset is gone), the tap downloads it.
    func download(_ family: String) async -> Bool {
        if state(of: family) == .onDevice { return true }
        failure = nil
        if let joined = joinable(for: family), let match = running[joined] {
            shown.insert(joined)
            asked.insert(joined)
            match.permission.allow()
            if let end = await wait(for: joined), end != .neededDownload { return isUsable(family) }
            if state(of: family) == .onDevice { return true }
        }
        shown.insert(family)
        asked.insert(family)
        downloads[family] = .downloading(0)
        return await run(family, trigger: .tap, allowsDownload: true).state == .onDevice
    }

    /// The running match a tap on the family, or the reader's activation, waits for: its
    /// own, or the launch's activation of its download (the reader's, or a remembered one's,
    /// started now, out of turn, when it was still queued). A family the catalog probe has
    /// not reached gets a match of its own, shown at once; the probe then passes it over.
    private func joinable(for family: String) -> String? {
        if running[family] != nil { return family }
        let download = AppleChineseFonts.download(of: family)
        if let launch = download.first(where: { running[$0]?.trigger.activates == true }) { return launch }
        guard let index = queue.firstIndex(where: { $0.trigger.activates && download.contains($0.family) }) else { return nil }
        let queued = queue.remove(at: index)
        begin(queued)
        return queued.family
    }

    /// Cancels the family's download (the ring's Cancel Download).
    func cancel(_ family: String) {
        running[family]?.match.cancel()
    }

    /// At launch, first of all (decision 79, design-2 §5.4): one match per remembered
    /// download not usable yet, with the download refused, off the main actor and one at a
    /// time, the download of the reader's family as the last process left it first (its
    /// activation then joins it, `activateReaderFont`). On the device, a download is usable
    /// in about 0.15 s with no network; removed by iOS, it is forgotten and its row shows the
    /// download icon. Until its match ends a family counts as present (`activating`). The
    /// task ends when the queue has.
    @discardableResult
    func activateRemembered() -> Task<Void, Never> {
        var covered: Set<String> = []
        var queued: [Queued] = []
        var skipped: Set<String> = []
        // One match per download: any family of it makes all of them usable.
        for remembered in remembered.sorted() where !isUsable(remembered) && !covered.contains(remembered) {
            let family = AppleChineseFonts.catalogFamily(for: remembered) ?? remembered
            let brings = Set(AppleChineseFonts.download(of: family)).union([remembered])
            covered.formUnion(brings)
            known.formUnion(brings)
            // A tap's match of it remembers what it brings, and shows itself.
            if running[family]?.trigger == .tap {
                skipped.formUnion(brings)
                continue
            }
            // The launch's, already.
            guard running[family] == nil, !queue.contains(where: { $0.family == family }) else { continue }
            queued.append(Queued(family: family, brings: brings, trigger: .launchRemembered))
        }
        // The reader's font first: the page waits for it.
        if let readerFamily, let first = queued.firstIndex(where: { $0.brings.contains(readerFamily) }) {
            queued.insert(queued.remove(at: first), at: 0)
        }
        activating.formUnion(covered)
        activating.subtract(skipped.subtracting(readerActivation))
        queue.append(contentsOf: queued)
        advance()
        return Task { await queueEnded() }
    }

    /// At launch, once the stored appearance is read: makes the reader's family usable,
    /// whatever it is, through the catalog family whose download brings it (Kaiti SC for
    /// STKaiti). On the device, it matches without the network; one iOS removed downloads
    /// again on whatever network there is, shown in the font list from `willBeginDownloading`
    /// on (decision 34). The launch's match of its download, under way or queued (started
    /// now), is joined and may download. True when the family was not usable when the
    /// process started and is now (the page is set again in it). The family is kept for the
    /// next launch.
    func activateReaderFont(_ readerFamily: String?) async -> Bool {
        noteReaderFamily(readerFamily)
        guard let readerFamily else { return false }
        guard !isUsable(readerFamily) else { return !usableAtStart.contains(readerFamily) }
        let family = AppleChineseFonts.catalogFamily(for: readerFamily) ?? readerFamily
        let brings = Set(AppleChineseFonts.download(of: family)).union([readerFamily])
        readerActivation = brings
        activating.formUnion(brings)
        known.formUnion(brings)
        let started = ContinuousClock.now
        var end: MatchEnd?
        if let joined = joinable(for: family), let match = running[joined] {
            match.permission.allow()
            end = await wait(for: joined)
        }
        if !isUsable(readerFamily), end == nil || end == .neededDownload {
            end = await run(family, trigger: .launchReaderFont, allowsDownload: true)
        }
        readerActivation = []
        activating.subtract(brings)
        logActivation(family, end: end ?? .canceled, since: started)
        return isUsable(readerFamily) && !usableAtStart.contains(readerFamily)
    }

    /// At launch, after the reader's font (decision 79; the owner's follow-up to
    /// requests-13): each other download of Apple's catalog that is neither remembered nor
    /// usable is matched once, with the download refused, after the remembered ones and one
    /// at a time, in the list's order. One on the device (downloaded before NovelHere
    /// remembered its fonts, or by another app) is usable and remembered: its row is drawn
    /// in its own face, with no tap. One that is not keeps its download icon; nothing is
    /// downloaded or forgotten. Its rows show what they showed until their match ends. Each
    /// download once per process; the task ends when the queue has.
    @discardableResult
    func probeCatalog() -> Task<Void, Never> {
        var queued: [Queued] = []
        for font in AppleChineseFonts.all {
            let download = AppleChineseFonts.download(of: font.family)
            guard !download.contains(where: known.contains) else { continue }
            known.formUnion(download)
            let family = download[0]
            guard !download.contains(where: { isUsable($0) || remembered.contains($0) }), running[family] == nil else { continue }
            queued.append(Queued(family: family, brings: Set(download), trigger: .launchProbe))
        }
        if !queued.isEmpty {
            if probe == nil { probe = ProbeRun(started: .now) }
            probe?.matches += queued.count
            queue.append(contentsOf: queued)
        }
        advance()
        return Task { await queueEnded() }
    }

    /// Both launch activations, for tests: the remembered downloads, then the reader's family.
    func activateAtLaunch(readerFamily: String?) async -> Bool {
        let remembered = activateRemembered()
        let reader = await activateReaderFont(readerFamily)
        await remembered.value
        return reader
    }

    /// The reader's family changed (or the launch read it): kept for the next launch, which
    /// matches its download first (decision 79).
    func noteReaderFamily(_ family: String?) {
        guard family != readerFamily else { return }
        readerFamily = family
        memory.saveReaderFamily(family)
    }

    /// Starts the queue's next match when none of its runs in turn; one made usable
    /// meanwhile (by the reader's match, a tap) is passed over.
    private func advance() {
        while !queueBusy, !queue.isEmpty {
            let next = queue.removeFirst()
            if isUsable(next.family) || running[next.family] != nil {
                queuedMatchEnded(next, end: nil, since: .now)
                continue
            }
            queueBusy = true
            begin(next) { [weak self] in
                self?.queueBusy = false
                self?.advance()
            }
        }
        guard queue.isEmpty, queueRunning == 0 else { return }
        for waiter in queueWaiters { waiter.resume() }
        queueWaiters = []
    }

    /// Starts a queued match, with the download refused (the reader's activation or a tap
    /// that joins it allows it).
    private func begin(_ queued: Queued, then next: (() -> Void)? = nil) {
        queueRunning += 1
        let started = start(queued.family, trigger: queued.trigger, allowsDownload: false)
        Task {
            let end = await finish(started)
            queuedMatchEnded(queued, end: end, since: started.watch.started)
            queueRunning -= 1
            if let next { next() } else { advance() }
        }
    }

    /// Waits until the queue is empty and its matches have ended.
    private func queueEnded() async {
        guard !queue.isEmpty || queueRunning > 0 else { return }
        await withCheckedContinuation { queueWaiters.append($0) }
    }

    /// A queued match ended (`end`), or was passed over (nil): its families count as present
    /// no longer, unless the reader's activation decides; the probe's last writes its line.
    private func queuedMatchEnded(_ queued: Queued, end: MatchEnd?, since started: ContinuousClock.Instant) {
        if let end { logActivation(queued.family, end: end, since: started) }
        activating.subtract(queued.brings.subtracting(readerActivation))
        guard queued.trigger == .launchProbe, var run = probe else { return }
        run.ended += 1
        if case .onDevice? = end { run.found += 1 }
        probe = run
        guard run.ended >= run.matches else { return }
        probe = nil
        let milliseconds = Int(((ContinuousClock.now - run.started) / .milliseconds(1)).rounded())
        let (found, matches) = (run.found, run.matches)
        record(FontDiagnostic(
            .probeEnded, family: 0, trigger: .launchProbe, network: FontDiagnostic.Network(network()),
            milliseconds: milliseconds, probed: matches, found: found))
        Self.logger.info("Font probe: \(found) of \(matches) downloads on the device, in \(milliseconds) ms")
    }

    private func logActivation(_ family: String, end: MatchEnd, since started: ContinuousClock.Instant) {
        let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
        Self.logger.info(
            "Font activation: \(family, privacy: .public) \(String(describing: end), privacy: .public) in \(milliseconds, format: .fixed(precision: 0)) ms"
        )
    }

    /// Waits for the end of the family's running match; nil when none is running.
    private func wait(for family: String) async -> MatchEnd? {
        await withCheckedContinuation { continuation in
            guard running[family] != nil else { return continuation.resume(returning: nil) }
            waiting[family, default: []].append(continuation)
        }
    }

    /// One match, to its end. A shown download that makes no progress says what it waits
    /// for, and fails as the stall policy says. A match that refuses the download ends at
    /// `willBeginDownloading` with `neededDownload`.
    private func run(_ family: String, trigger: FontDiagnostic.Trigger, allowsDownload: Bool) async -> MatchEnd {
        await finish(start(family, trigger: trigger, allowsDownload: allowsDownload))
    }

    /// Starts a match: CoreText begins at once, off the main actor.
    private func start(_ family: String, trigger: FontDiagnostic.Trigger, allowsDownload: Bool) -> Running {
        let permission = DownloadPermission(allows: allowsDownload)
        let match = matcher.match(family: family, allowsDownload: { permission.ask() })
        let started = Running(
            family: family, match: match, permission: permission, trigger: trigger, watch: Watch(started: .now))
        running[family] = started
        let network = network()
        // The probe logs what it finds, not each of its 20 or so matches (`probeEnded`).
        if trigger != .launchProbe {
            record(FontDiagnostic(
                .matchStarted, family: AppleChineseFonts.diagnosticCode(of: family), trigger: trigger,
                network: FontDiagnostic.Network(network)))
        }
        Self.logger.info(
            "Font match: \(family, privacy: .public) started (\(trigger.rawValue, privacy: .public), download \(allowsDownload ? "allowed" : "refused", privacy: .public), network: \(String(describing: network), privacy: .public))"
        )
        return started
    }

    /// A started match, to its end.
    private func finish(_ started: Running) async -> MatchEnd {
        let family = started.family
        let match = started.match
        let permission = started.permission
        let trigger = started.trigger
        let watch = started.watch
        let clock = ContinuousClock()
        let code = AppleChineseFonts.diagnosticCode(of: family)
        let ticker = Task { [weak self] in
            let tick = self?.stallPolicy.tick ?? .milliseconds(500)
            while !Task.isCancelled {
                try? await Task.sleep(for: tick)
                guard !Task.isCancelled, let self else { return }
                check(family, watch: watch, match: match)
            }
        }
        var state = FontDownloadState.notDownloaded
        var didDownload = false
        for await event in match.events {
            if watch.mark.advances(with: event) { watch.lastProgress = clock.now }
            watch.activity.apply(event)
            switch event {
            case .willBeginDownloading:
                didDownload = true
                // The launch's activation downloads: from now on it is a download the list
                // shows, and the family (with those its download brings) is not on the device
                // meanwhile.
                shown.insert(family)
                activating.subtract(AppleChineseFonts.download(of: family))
            default:
                break
            }
            state.apply(event)
            if shown.contains(family), case .downloading = state {
                downloads[family] = state
                if activity[family] != watch.activity { activity[family] = watch.activity }
            }
            check(family, watch: watch, match: match)
        }
        ticker.cancel()
        running[family] = nil
        downloads[family] = nil
        activity[family] = nil
        shown.remove(family)
        let network = self.network()
        let end: MatchEnd
        if let timedOut = watch.timedOut {
            end = .failed(timedOut)
        } else {
            switch state {
            case .onDevice: end = .onDevice(downloaded: didDownload)
            case .failed(let failure): end = .failed(FontStallPolicy.failure(failure, on: network))
            case .notDownloaded, .downloading: end = permission.wasRefused ? .neededDownload : .canceled
            }
        }
        let seconds = (clock.now - watch.started) / .seconds(1)
        switch end {
        case .onDevice(let downloaded):
            madeUsable(family)
            Self.logger.info(
                "Font match: \(family, privacy: .public) on the device\(downloaded ? " (downloaded)" : "", privacy: .public) after \(seconds, format: .fixed(precision: 1)) s")
            #if DEBUG
                let face = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: 17)
                Self.logger.info(
                    "Font match: \(family, privacy: .public) listed by UIFont.familyNames \(self.registered.contains(family)); its face \(face.fontName, privacy: .public) of family \(face.familyName, privacy: .public)"
                )
            #endif
        case .neededDownload:
            forget(AppleChineseFonts.download(of: family))
            Self.logger.info(
                "Font match: \(family, privacy: .public) not on the device (download refused) after \(seconds, format: .fixed(precision: 1)) s"
            )
        case .failed(let reason):
            Self.logger.error(
                "Font match: \(family, privacy: .public) failed (\(String(describing: reason), privacy: .public), network \(String(describing: network), privacy: .public)) after \(seconds, format: .fixed(precision: 1)) s"
            )
        case .canceled:
            Self.logger.info("Font match: \(family, privacy: .public) canceled after \(seconds, format: .fixed(precision: 1)) s")
        }
        if trigger != .launchProbe || end != .neededDownload {
            record(end.diagnostic(
                family: code, trigger: trigger, network: FontDiagnostic.Network(network),
                milliseconds: Int(((clock.now - watch.started) / .milliseconds(1)).rounded()),
                bytes: didDownload ? watch.activity.totalBytes : nil))
        }
        if asked.remove(family) != nil, case .failed(let reason) = end {
            failure = Failure(family: family, reason: reason)
        }
        for waiter in waiting.removeValue(forKey: family) ?? [] { waiter.resume(returning: end) }
        return end
    }

    /// A match ended on the device: the family, and the families its download brings that
    /// came with it, are usable in this process and remembered for the next ones.
    private func madeUsable(_ family: String) {
        matched.insert(family)
        let listed = Set(familyNames())
        let brought = AppleChineseFonts.download(of: family).filter { $0 == family || listed.contains($0) || resolves($0) }
        matched.formUnion(brought.filter { !listed.contains($0) })
        remember(brought)
        registered = listed
        generation += 1
    }

    private func remember(_ families: [String]) {
        let before = remembered
        remembered.formUnion(families)
        if remembered != before { memory.save(remembered) }
    }

    /// iOS removed the download: its families are forgotten, unless one is usable in this
    /// process all the same.
    private func forget(_ families: [String]) {
        let before = remembered
        remembered.subtract(families.filter { !isUsable($0) })
        if remembered != before { memory.save(remembered) }
    }

    /// Applies the stall policy to a running match: what its row says, or its failure.
    private func check(_ family: String, watch: Watch, match: FontMatch) {
        guard watch.timedOut == nil else { return }
        let idle = ContinuousClock.now - watch.lastProgress
        let network = self.network()
        let verdict = stallPolicy.verdict(idle: idle, network: network)
        var wait: FontDownloadWait?
        switch verdict {
        case .downloading:
            wait = nil
        case .waiting(let reason):
            wait = reason
        case .failed(let failure):
            watch.timedOut = failure
            Self.logger.error(
                "Font match: \(family, privacy: .public) canceled: offline, no progress for \(idle / .seconds(1), format: .fixed(precision: 1)) s"
            )
            match.cancel()
            return
        }
        guard watch.activity.wait != wait else { return }
        watch.activity.wait = wait
        if shown.contains(family), downloads[family] != nil { activity[family] = watch.activity }
        Self.logger.info(
            "Font match: \(family, privacy: .public) \(wait.map { "waiting for \($0)" } ?? "no longer waiting", privacy: .public) (no progress for \(idle / .seconds(1), format: .fixed(precision: 1)) s, network \(String(describing: network), privacy: .public))"
        )
    }

    /// The family's face is in this process: a face of that family, not a fallback.
    nonisolated static func resolves(_ family: String) -> Bool {
        UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: 17).familyName == family
    }

    /// How a match ended.
    private enum MatchEnd: Equatable, CustomStringConvertible {
        case onDevice(downloaded: Bool)
        /// Not on the device, and the download refused.
        case neededDownload
        case failed(FontDownloadFailure)
        case canceled

        var state: FontDownloadState {
            switch self {
            case .onDevice: .onDevice
            case .neededDownload, .canceled: .notDownloaded
            case .failed(let failure): .failed(failure)
            }
        }

        var description: String {
            switch self {
            case .onDevice(let downloaded): downloaded ? "downloaded" : "on the device"
            case .neededDownload: "not on the device"
            case .failed(let failure): "failed (\(failure))"
            case .canceled: "canceled"
            }
        }

        func diagnostic(
            family: Int, trigger: FontDiagnostic.Trigger, network: FontDiagnostic.Network, milliseconds: Int, bytes: Int64?
        ) -> FontDiagnostic {
            let outcome: FontDiagnostic.Outcome
            var failure: FontDiagnostic.Failure?
            switch self {
            case .onDevice(let downloaded): outcome = downloaded ? .downloaded : .onDevice
            case .neededDownload: outcome = .neededDownload
            case .failed(let reason):
                outcome = .failed
                failure = FontDiagnostic.Failure(reason)
            case .canceled: outcome = .canceled
            }
            return FontDiagnostic(
                .matchEnded, family: family, trigger: trigger, network: network, outcome: outcome, failure: failure,
                milliseconds: milliseconds, bytes: bytes)
        }
    }

    /// A match the launch queued: the catalog family it matches, the families that count as
    /// present until it ends (a remembered download's), and why it runs.
    private struct Queued {
        let family: String
        let brings: Set<String>
        let trigger: FontDiagnostic.Trigger
    }

    /// The catalog probe under way: its matches, those ended, and those on the device.
    private struct ProbeRun {
        let started: ContinuousClock.Instant
        var matches = 0
        var ended = 0
        var found = 0
    }

    private struct Running {
        let family: String
        let match: FontMatch
        let permission: DownloadPermission
        let trigger: FontDiagnostic.Trigger
        let watch: Watch
    }

    /// Whether a match may download, asked on CoreText's queue at `willBeginDownloading`: a
    /// launch's match refuses until the user taps its row.
    private nonisolated final class DownloadPermission: Sendable {
        private struct State {
            var allows: Bool
            var refused = false
        }

        private let state: OSAllocatedUnfairLock<State>

        init(allows: Bool) {
            state = OSAllocatedUnfairLock(initialState: State(allows: allows))
        }

        func allow() {
            state.withLock { $0.allows = true }
        }

        /// Asked at `willBeginDownloading`; a refusal is noted.
        func ask() -> Bool {
            state.withLock { state in
                if !state.allows { state.refused = true }
                return state.allows
            }
        }

        var wasRefused: Bool { state.withLock { $0.refused } }
    }

    /// A running match's progress clock.
    private final class Watch {
        let started: ContinuousClock.Instant
        var lastProgress: ContinuousClock.Instant
        var mark = FontMatchMark()
        /// What its row says besides the ring.
        var activity = FontDownloadActivity()
        /// The stall policy failed the match.
        var timedOut: FontDownloadFailure?

        init(started: ContinuousClock.Instant) {
            self.started = started
            lastProgress = started
        }
    }
}

/// What the fonts keep across processes (decision 79): the Apple families NovelHere made
/// usable on this device, and the reader's family, whose download the next launch matches
/// first. The app's defaults, like its other preferences; memory in tests.
struct FontMemory {
    static let key = "fonts.rememberedFamilies"
    static let readerKey = "fonts.readerFamily"

    let load: () -> Set<String>
    let save: (Set<String>) -> Void
    let loadReaderFamily: () -> String?
    let saveReaderFamily: (String?) -> Void

    static func defaults(_ defaults: UserDefaults) -> FontMemory {
        FontMemory(
            load: { Set(defaults.stringArray(forKey: key) ?? []) },
            save: { defaults.set($0.sorted(), forKey: key) },
            loadReaderFamily: { defaults.string(forKey: readerKey) },
            saveReaderFamily: { family in
                if let family { defaults.set(family, forKey: readerKey) } else { defaults.removeObject(forKey: readerKey) }
            })
    }
}

extension FontDiagnostic.Trigger {
    /// The launch's activation of a font (the reader's, or a remembered one): a tap on its
    /// row, or on a sibling's, joins it.
    nonisolated var activates: Bool { self == .launchReaderFont || self == .launchRemembered }
}

extension FontDiagnostic.Network {
    nonisolated init(_ network: FontNetwork) {
        self = switch network {
        case .offline: .offline
        case .cellularOnly: .cellularOnly
        case .lowDataMode: .lowDataMode
        case .other: .other
        }
    }
}

extension FontDiagnostic.Failure {
    nonisolated init(_ failure: FontDownloadFailure) {
        self = switch failure {
        case .connection: .connection
        case .wifiRequired: .wifiRequired
        case .lowDataMode: .lowDataMode
        case .notFound: .notFound
        case .other: .other
        }
    }
}
