import CoreText
import Foundation
import Network
import Observation
import OSLog
import UIKit
import os

/// Why one of Apple's fonts did not download (design-2 §5.3).
nonisolated enum FontDownloadFailure: Sendable, Hashable {
    /// No connection: a network error, the device offline, or no progress for
    /// `FontDownloader.noProgressTimeout` ("Check your internet connection and try again.").
    case connection
    /// The match ended without a font of that family.
    case notFound
    /// Any other error of the font service ("iOS couldn't download this font.").
    case other
}

/// One step of a font match (`CTFontDescriptorMatchFontDescriptorsWithProgressHandler`),
/// as the font list needs it.
nonisolated enum FontMatchEvent: Sendable, Hashable {
    case willBeginDownloading
    /// The download's progress, 0 ... 100 (`kCTFontDescriptorMatchingPercentage`).
    case downloading(percent: Double)
    case didMatch
    case didFail(FontDownloadFailure)
    /// The match ended, with or without a match before.
    case didFinish
    /// Canceled: by Cancel Download, by the no-progress timeout, or at
    /// `willBeginDownloading` when no download is allowed (the launch's activation on a
    /// constrained path, the report's probe).
    case canceled
}

/// A family's state in the font list (design-2 §5.4).
nonisolated enum FontDownloadState: Sendable, Hashable {
    /// Usable in this process: listed by `UIFont.familyNames`, or matched in it.
    case onDevice
    case notDownloaded
    /// The share downloaded, 0 ... 1.
    case downloading(Double)
    case failed(FontDownloadFailure)

    /// The state after one step of a match. Nothing undoes a match; a failure stays through
    /// the match's end; the end with no match is "not found"; a cancel goes back to not
    /// downloaded.
    mutating func apply(_ event: FontMatchEvent) {
        if self == .onDevice { return }
        switch event {
        case .willBeginDownloading:
            self = .downloading(0)
        case .downloading(let percent):
            self = .downloading(percent.isFinite ? min(max(percent / 100, 0), 1) : 0)
        case .didMatch:
            self = .onDevice
        case .didFail(let failure):
            self = .failed(failure)
        case .didFinish:
            if case .failed = self { return }
            self = .failed(.notFound)
        case .canceled:
            if case .failed = self { return }
            self = .notDownloaded
        }
    }
}

/// A match under way: its steps, and a way to cancel it (the stream then ends with
/// `.canceled` at once).
nonisolated struct FontMatch: Sendable {
    let events: AsyncStream<FontMatchEvent>
    let cancel: @Sendable () -> Void
}

/// What matches (and downloads) a font family: CoreText in the app, a script in tests and
/// under `-HBFontDownloadFail 1`.
nonisolated protocol FontMatching: Sendable {
    /// Starts matching the family. `allowsDownload` is asked at `willBeginDownloading`: false
    /// cancels the match there, so nothing is downloaded.
    func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch
}

/// Matches a family with `CTFontDescriptorMatchFontDescriptorsWithProgressHandler`, which
/// downloads one of Apple's fonts when it is not on the device and makes it usable in this
/// process (iOS 6; no entitlement). The work and its progress run on CoreText's private
/// queue, off the main thread.
nonisolated struct CoreTextFontMatcher: FontMatching {
    func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch {
        let (events, continuation) = AsyncStream.makeStream(of: FontMatchEvent.self)
        let ended = OSAllocatedUnfairLock(initialState: false)
        // Ends the stream once, with a last step; later steps and ends are dropped.
        let end: @Sendable (FontMatchEvent) -> Void = { last in
            let isFirst = ended.withLock { isEnded in
                defer { isEnded = true }
                return !isEnded
            }
            guard isFirst else { return }
            continuation.yield(last)
            continuation.finish()
        }
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let started = CTFontDescriptorMatchFontDescriptorsWithProgressHandler([descriptor] as CFArray, nil) { state, progress in
            // Canceled: false stops CoreText at its next step.
            guard !ended.withLock({ $0 }) else { return false }
            let parameters = progress as NSDictionary
            switch state {
            case .willBeginDownloading:
                guard allowsDownload() else {
                    end(.canceled)
                    return false
                }
                continuation.yield(.willBeginDownloading)
            case .downloading:
                let percent = (parameters[kCTFontDescriptorMatchingPercentage as String] as? NSNumber)?.doubleValue ?? 0
                continuation.yield(.downloading(percent: percent))
            case .didMatch:
                continuation.yield(.didMatch)
            case .didFailWithError:
                let error = parameters[kCTFontDescriptorMatchingError as String] as? NSError
                continuation.yield(.didFail(Self.failure(for: error)))
            case .didFinish:
                end(.didFinish)
            default:
                break
            }
            return true
        }
        if !started {
            continuation.yield(.didFail(.other))
            end(.didFinish)
        }
        return FontMatch(events: events, cancel: { end(.canceled) })
    }

    /// A network error, here or underneath, is a connection failure; anything else is the
    /// font service's.
    static func failure(for error: NSError?) -> FontDownloadFailure {
        let networkCodes: Set<Int32> = [ENETDOWN, ENETUNREACH, EHOSTUNREACH, ETIMEDOUT, ECONNRESET, ECONNREFUSED, ENOTCONN]
        var current = error
        while let error = current {
            if error.domain == NSURLErrorDomain { return .connection }
            if error.domain == NSPOSIXErrorDomain, networkCodes.contains(Int32(truncatingIfNeeded: error.code)) {
                return .connection
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .other
    }
}

/// The device's network path as the fonts need it: whether there is one, and whether it is
/// unconstrained (neither expensive nor constrained: Wi-Fi without Low Data Mode), the only
/// path a purged font is downloaded again on without asking (design-2 §5.4).
nonisolated final class FontPathMonitor: Sendable {
    static let shared = FontPathMonitor()

    private struct Path {
        var isOnline: Bool
        var isUnconstrained: Bool
    }

    private let monitor = NWPathMonitor()
    private let path = OSAllocatedUnfairLock<Path?>(initialState: nil)

    private init() {
        monitor.pathUpdateHandler = { [path] update in
            let isOnline = update.status == .satisfied
            path.withLock { $0 = Path(isOnline: isOnline, isUnconstrained: isOnline && !update.isExpensive && !update.isConstrained) }
        }
        monitor.start(queue: DispatchQueue(label: "com.chrisyuanzhong.HereBook.FontPathMonitor", qos: .utility))
    }

    /// False until the first path is known.
    var isUnconstrained: Bool { path.withLock { $0?.isUnconstrained ?? false } }
    /// True until the first path is known.
    var isOnline: Bool { path.withLock { $0?.isOnline ?? true } }
}

/// Apple's downloadable Chinese fonts in the reader (design-2 §5.4): each family's state,
/// a download on the user's tap with its progress and Cancel, and at launch the activation
/// of the reader's family with no UI. A family is on the device once this process can use
/// it (`UIFont.familyNames`, read again when the fonts change and when the app comes to
/// the foreground).
@Observable
final class FontDownloader {
    /// A download that failed, for the font list's alert.
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let family: String
        let reason: FontDownloadFailure
    }

    /// Without a step from the match for this long, a download is canceled as a connection
    /// failure (design-2 §5.3).
    static let defaultNoProgressTimeout = Duration.seconds(30)

    /// The families this process can use, as `UIFont.familyNames` lists them.
    private(set) var registered: Set<String> = []
    /// Grows each time the families are read again: the font list sets its rows again.
    private(set) var generation = 0
    /// The families downloading on the user's tap, by family. A family not here is on the
    /// device or not downloaded.
    private(set) var downloads: [String: FontDownloadState] = [:]
    /// The families being made usable at launch, quietly.
    private(set) var activating: Set<String> = []
    /// The last download that failed while the font list could show it.
    var failure: Failure?

    @ObservationIgnored let noProgressTimeout: Duration
    @ObservationIgnored private let matcher: any FontMatching
    @ObservationIgnored private let familyNames: () -> [String]
    @ObservationIgnored private let unconstrainedPath: @Sendable () -> Bool
    @ObservationIgnored private let isOnline: @Sendable () -> Bool
    @ObservationIgnored private let notifications: NotificationCenter
    /// The families matched in this process: on the device even if the system's list
    /// names them otherwise.
    @ObservationIgnored private var matched: Set<String> = []
    @ObservationIgnored private var running: [String: FontMatch] = [:]
    @ObservationIgnored private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []
    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Fonts")

    init(
        matcher: any FontMatching = CoreTextFontMatcher(),
        familyNames: @escaping () -> [String] = { UIFont.familyNames },
        unconstrainedPath: @escaping @Sendable () -> Bool = { FontPathMonitor.shared.isUnconstrained },
        isOnline: @escaping @Sendable () -> Bool = { FontPathMonitor.shared.isOnline },
        notifications: NotificationCenter = .default,
        noProgressTimeout: Duration = FontDownloader.defaultNoProgressTimeout
    ) {
        self.matcher = matcher
        self.familyNames = familyNames
        self.unconstrainedPath = unconstrainedPath
        self.isOnline = isOnline
        self.notifications = notifications
        self.noProgressTimeout = noProgressTimeout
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

    /// The family's state now.
    func state(of family: String) -> FontDownloadState {
        if registered.contains(family) || matched.contains(family) { return .onDevice }
        return downloads[family] ?? .notDownloaded
    }

    /// Reads the system's families again.
    func refresh() {
        registered = Set(familyNames())
        generation += 1
    }

    /// Downloads a family on the user's tap, showing its progress. True when it is on the
    /// device at the end; a failure is in `failure`, a cancel leaves no trace.
    func download(_ family: String) async -> Bool {
        if state(of: family) == .onDevice { return true }
        guard running[family] == nil else { return false }
        failure = nil
        downloads[family] = .downloading(0)
        Self.logger.info("Font download: \(family, privacy: .public) started")
        let outcome = await run(family, showsProgress: true) { true }
        downloads[family] = nil
        switch outcome {
        case .onDevice:
            Self.logger.info("Font download: \(family, privacy: .public) on the device")
            return true
        case .failed(let reason):
            Self.logger.error("Font download: \(family, privacy: .public) failed (\(String(describing: reason), privacy: .public))")
            failure = Failure(family: family, reason: reason)
        case .notDownloaded, .downloading:
            Self.logger.info("Font download: \(family, privacy: .public) canceled")
        }
        return false
    }

    /// Cancels the family's download (the ring's Cancel Download).
    func cancel(_ family: String) {
        running[family]?.cancel()
    }

    /// Makes the family usable in this process with no UI (at launch, for the reader's font,
    /// design-2 §5.4). An asset on the device matches without the network; one iOS purged is
    /// downloaded again only on an unconstrained path, and otherwise the match is canceled
    /// at `willBeginDownloading` and the family shows Not Downloaded. True when it is on the
    /// device at the end.
    func activate(_ family: String) async -> Bool {
        if state(of: family) == .onDevice { return true }
        guard running[family] == nil else { return false }
        activating.insert(family)
        defer { activating.remove(family) }
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await run(family, showsProgress: false, allowsDownload: unconstrainedPath)
        let milliseconds = (clock.now - started) / .milliseconds(1)
        Self.logger.info(
            "Font activation: \(family, privacy: .public) \(String(describing: outcome), privacy: .public) in \(milliseconds, format: .fixed(precision: 0)) ms"
        )
        return outcome == .onDevice
    }

    /// One match, to its end: the state it ends in. The match is canceled as a connection
    /// failure when no step comes for `noProgressTimeout`.
    private func run(
        _ family: String, showsProgress: Bool, allowsDownload: @escaping @Sendable () -> Bool
    ) async -> FontDownloadState {
        let match = matcher.match(family: family, allowsDownload: allowsDownload)
        running[family] = match
        let watchdog = Watchdog(timeout: noProgressTimeout, match: match)
        watchdog.arm()
        var state = FontDownloadState.notDownloaded
        var didDownload = false
        for await event in match.events {
            watchdog.arm()
            if event == .willBeginDownloading { didDownload = true }
            state.apply(event)
            if showsProgress, case .downloading = state { downloads[family] = state }
        }
        watchdog.disarm()
        running[family] = nil
        if watchdog.didFire { state = .failed(.connection) }
        if state == .failed(.other), !isOnline() { state = .failed(.connection) }
        if state == .onDevice {
            matched.insert(family)
            if didDownload { Self.logger.info("Font match: \(family, privacy: .public) was downloaded") }
            refresh()
        }
        return state
    }

    /// Cancels a match when it makes no progress for its timeout.
    private final class Watchdog {
        let timeout: Duration
        let match: FontMatch
        private(set) var didFire = false
        private var task: Task<Void, Never>?

        init(timeout: Duration, match: FontMatch) {
            self.timeout = timeout
            self.match = match
        }

        func arm() {
            task?.cancel()
            task = Task { [weak self, timeout] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self else { return }
                didFire = true
                match.cancel()
            }
        }

        func disarm() {
            task?.cancel()
            task = nil
        }
    }
}
