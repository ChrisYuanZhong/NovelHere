import CoreText
import Foundation
import Observation
import OSLog
import UIKit

/// Apple's downloadable Chinese fonts in the reader (design-2 §5.4): each family's state,
/// a download on the user's tap with its progress, what it waits for when iOS holds it, and
/// Cancel, and at launch the activation of the reader's family. A family is on the device
/// once this process can use it (`UIFont.familyNames`, read again when the fonts change and
/// when the app comes to the foreground). Nothing here depends on the kind of network
/// (decision 34); iOS itself downloads Apple's fonts over Wi-Fi only (decision 32).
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
    /// What a shown download's row says besides its ring, by family.
    private(set) var activity: [String: FontDownloadActivity] = [:]
    /// The families being made usable at launch, quietly (no download needed so far).
    private(set) var activating: Set<String> = []
    /// The last download that failed while the font list could show it.
    var failure: Failure?

    @ObservationIgnored let stallPolicy: FontStallPolicy
    @ObservationIgnored private let matcher: any FontMatching
    @ObservationIgnored private let familyNames: () -> [String]
    @ObservationIgnored private let network: @Sendable () -> FontNetwork
    @ObservationIgnored private let notifications: NotificationCenter
    /// The families matched in this process: on the device even if the system's list
    /// names them otherwise.
    @ObservationIgnored private var matched: Set<String> = []
    @ObservationIgnored private var running: [String: FontMatch] = [:]
    /// The running matches the font list shows (a tap's download; the launch's activation
    /// once it downloads, or once the user taps its row).
    @ObservationIgnored private var shown: Set<String> = []
    /// The running matches the user asked for: a failure shows the alert.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []
    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Fonts")

    init(
        matcher: any FontMatching = CoreTextFontMatcher(),
        familyNames: @escaping () -> [String] = { UIFont.familyNames },
        network: @escaping @Sendable () -> FontNetwork = { FontPathMonitor.shared.network },
        notifications: NotificationCenter = .default,
        stallPolicy: FontStallPolicy = .standard
    ) {
        self.matcher = matcher
        self.familyNames = familyNames
        self.network = network
        self.notifications = notifications
        self.stallPolicy = stallPolicy
        registered = Set(familyNames())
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

    /// Reads the system's families again.
    func refresh() {
        registered = Set(familyNames())
        generation += 1
    }

    /// Downloads a family on the user's tap, on whatever network there is, showing its
    /// progress. True when it is on the device at the end; a failure is in `failure`, a
    /// cancel leaves no trace. A family the launch is matching already is shown from then
    /// on, and that match ends it (false here).
    func download(_ family: String) async -> Bool {
        if state(of: family) == .onDevice { return true }
        failure = nil
        guard running[family] == nil else {
            shown.insert(family)
            asked.insert(family)
            activating.remove(family)
            if downloads[family] == nil { downloads[family] = .downloading(0) }
            return false
        }
        shown.insert(family)
        asked.insert(family)
        downloads[family] = .downloading(0)
        return await run(family) == .onDevice
    }

    /// Cancels the family's download (the ring's Cancel Download).
    func cancel(_ family: String) {
        running[family]?.cancel()
    }

    /// Makes the family usable in this process (at launch, for the reader's font, design-2
    /// §5.4). An asset on the device matches without the network and with no UI; one iOS
    /// purged is downloaded again on whatever network there is, shown in the font list from
    /// `willBeginDownloading` on. True when it is on the device at the end.
    func activate(_ family: String) async -> Bool {
        if state(of: family) == .onDevice { return true }
        guard running[family] == nil else { return false }
        activating.insert(family)
        defer { activating.remove(family) }
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await run(family)
        let milliseconds = (clock.now - started) / .milliseconds(1)
        Self.logger.info(
            "Font activation: \(family, privacy: .public) \(String(describing: outcome), privacy: .public) in \(milliseconds, format: .fixed(precision: 0)) ms"
        )
        return outcome == .onDevice
    }

    /// One match, to its end: the state it ends in. A shown download that makes no progress
    /// says what it waits for, and fails as the stall policy says.
    private func run(_ family: String) async -> FontDownloadState {
        let match = matcher.match(family: family, allowsDownload: { true })
        running[family] = match
        let clock = ContinuousClock()
        let watch = Watch(started: clock.now)
        Self.logger.info("Font match: \(family, privacy: .public) started (network: \(String(describing: self.network()), privacy: .public))")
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
                // shows, and the reader's font is not on the device meanwhile.
                shown.insert(family)
                activating.remove(family)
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
        if let timedOut = watch.timedOut {
            state = .failed(timedOut)
        } else if case .failed(let failure) = state {
            state = .failed(FontStallPolicy.failure(failure, on: network))
        }
        let seconds = (clock.now - watch.started) / .seconds(1)
        switch state {
        case .onDevice:
            matched.insert(family)
            Self.logger.info(
                "Font match: \(family, privacy: .public) on the device\(didDownload ? " (downloaded)" : "", privacy: .public) after \(seconds, format: .fixed(precision: 1)) s")
            refresh()
            #if DEBUG
                let face = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: 17)
                Self.logger.info(
                    "Font match: \(family, privacy: .public) listed by UIFont.familyNames \(self.registered.contains(family)); its face \(face.fontName, privacy: .public) of family \(face.familyName, privacy: .public)"
                )
            #endif
        case .failed(let reason):
            Self.logger.error(
                "Font match: \(family, privacy: .public) failed (\(String(describing: reason), privacy: .public), network \(String(describing: network), privacy: .public)) after \(seconds, format: .fixed(precision: 1)) s"
            )
        case .notDownloaded, .downloading:
            Self.logger.info("Font match: \(family, privacy: .public) canceled after \(seconds, format: .fixed(precision: 1)) s")
        }
        if asked.remove(family) != nil, case .failed(let reason) = state {
            failure = Failure(family: family, reason: reason)
        }
        return state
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
