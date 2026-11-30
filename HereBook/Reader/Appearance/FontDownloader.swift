import CoreText
import Foundation
import Network
import Observation
import OSLog
import UIKit
import os

/// Why one of Apple's fonts did not download (design-2 §5.3).
nonisolated enum FontDownloadFailure: Sendable, Hashable {
    /// No connection: a network error, or the device offline for `FontStallPolicy.timeout`
    /// ("Check your internet connection and try again.").
    case connection
    /// The match failed while the device had cellular data only: iOS downloads its fonts
    /// over Wi-Fi only (decision 32).
    case wifiRequired
    /// The match failed while the network was in Low Data Mode, where iOS does not download
    /// its fonts (decision 32).
    case lowDataMode
    /// The match ended without a font of that family.
    case notFound
    /// Any other error of the font service ("iOS couldn't download this font.").
    case other
}

/// How far a download got, as CoreText reports it during `downloading`: the bytes of the
/// assets (`kCTFontDescriptorMatchingTotalDownloadedSize` of `TotalAssetSize`) and the
/// percentage (`kCTFontDescriptorMatchingPercentage`, 0 ... 100).
nonisolated struct FontDownloadProgress: Sendable, Hashable {
    var percent: Double?
    var downloadedBytes: Int64?
    /// Zero or nil when CoreText does not know it yet.
    var totalBytes: Int64?

    init(percent: Double? = nil, downloadedBytes: Int64? = nil, totalBytes: Int64? = nil) {
        self.percent = percent
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }

    /// The share downloaded, 0 ... 1: the bytes when the total is known, else the
    /// percentage; nil when there is neither.
    var fraction: Double? {
        if let totalBytes, totalBytes > 0, let downloadedBytes {
            return min(max(Double(downloadedBytes) / Double(totalBytes), 0), 1)
        }
        if let percent, percent.isFinite { return min(max(percent / 100, 0), 1) }
        return nil
    }
}

/// One step of a font match (`CTFontDescriptorMatchFontDescriptorsWithProgressHandler`),
/// as the font list needs it.
///
/// What CoreText sends for a download (iOS 27.2, logged in decision 32): `willBeginDownloading`
/// with the sizes, then `stalled` every half second with the same numbers while the asset
/// downloads (no `downloading` and no byte count until it is done), then
/// `didFinishDownloading` with the bytes and percentage of the assets done so far; again for
/// each asset of the family (Heiti SC has two); then `didMatch` and `didFinish`.
nonisolated enum FontMatchEvent: Sendable, Hashable {
    /// `willBeginQuerying`: the match asks Apple's font catalog.
    case querying
    /// `stalled`: CoreText's heartbeat while it waits for the server or an asset downloads;
    /// it says nothing about the download itself.
    case stalled
    case willBeginDownloading
    /// The numbers of `willBeginDownloading`, `downloading` and `didFinishDownloading`.
    case downloading(FontDownloadProgress)
    case didFinishDownloading
    case didMatch
    case didFail(FontDownloadFailure)
    /// The match ended, with or without a match before.
    case didFinish
    /// Canceled: by Cancel Download, by the stall policy (offline), or at
    /// `willBeginDownloading` when no download is allowed (the report's probe).
    case canceled

    /// A download step with only a percentage, 0 ... 100.
    static func downloading(percent: Double) -> FontMatchEvent {
        .downloading(FontDownloadProgress(percent: percent))
    }
}

/// A family's state in the font list (design-2 §5.4).
nonisolated enum FontDownloadState: Sendable, Hashable {
    /// Usable in this process: listed by `UIFont.familyNames`, or matched in it.
    case onDevice
    case notDownloaded
    /// The share downloaded, 0 ... 1.
    case downloading(Double)
    case failed(FontDownloadFailure)

    /// The state after one step of a match. Nothing undoes a match; the ring never goes
    /// back (the next asset of the family keeps it where it is); a failure stays through
    /// the match's end unless the download goes on; the end with no match is "not found";
    /// a cancel goes back to not downloaded.
    mutating func apply(_ event: FontMatchEvent) {
        if self == .onDevice { return }
        switch event {
        case .querying, .stalled, .didFinishDownloading:
            break
        case .willBeginDownloading:
            if case .downloading = self { return }
            self = .downloading(0)
        case .downloading(let progress):
            let current: Double = if case .downloading(let fraction) = self { fraction } else { 0 }
            self = .downloading(max(current, progress.fraction ?? current))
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

/// Tells a match's progress from its repeats (decision 32): a later phase, or more bytes or
/// a higher percentage than before, is progress. A stall, an error, or a step that repeats
/// the numbers already seen is not: before, any step counted, so a match that kept
/// reporting the same numbers never timed out and its ring stood still.
nonisolated struct FontMatchMark: Sendable, Hashable {
    private var phase = 0
    private var bytes: Int64 = -1
    private var percent: Double = -1

    init() {}

    /// Records the step; true when it is progress.
    mutating func advances(with event: FontMatchEvent) -> Bool {
        let rank: Int
        switch event {
        case .querying:
            rank = 1
        case .willBeginDownloading:
            // The next asset of the family (Heiti SC has two): its numbers start again.
            if phase >= 3 {
                phase = 2
                bytes = -1
                percent = -1
                return true
            }
            rank = 2
        case .downloading(let progress):
            var moved = phase < 2
            phase = max(phase, 2)
            if let downloaded = progress.downloadedBytes, downloaded > bytes {
                bytes = downloaded
                moved = true
            }
            if let value = progress.percent, value.isFinite, value > percent {
                percent = value
                moved = true
            }
            return moved
        case .didFinishDownloading:
            rank = 3
        case .didMatch:
            rank = 4
        case .didFinish:
            rank = 5
        case .stalled, .didFail, .canceled:
            return false
        }
        guard rank > phase else { return false }
        phase = rank
        return true
    }
}

/// The device's network as the fonts need it (decision 32). iOS downloads Apple's fonts
/// with cellular data and Low Data Mode not allowed (nsurlsessiond applies
/// `allowsCellularAccess=2 allowsConstrainedNetworkAccess=2` to the asset's download).
nonisolated enum FontNetwork: Sendable, Hashable {
    case offline
    /// Cellular data and no Wi-Fi or wired path: iOS holds its font downloads for Wi-Fi.
    case cellularOnly
    /// Wi-Fi or wired in Low Data Mode: iOS holds its font downloads until it is off.
    case lowDataMode
    /// Wi-Fi or wired without Low Data Mode, or not known yet.
    case other
}

/// What a download that makes no progress waits for, as its row says it.
nonisolated enum FontDownloadWait: Sendable, Hashable {
    /// Cellular data only: iOS downloads Apple's fonts over Wi-Fi only.
    case wifi
    /// Low Data Mode: iOS does not download Apple's fonts in it.
    case lowDataModeOff
    /// No network.
    case network
}

/// What a download shows and does after a time without progress (decision 32). CoreText
/// reports no bytes while an asset downloads, so no progress for a while is normal on a
/// network iOS downloads on: there the download goes on until it ends or the user cancels.
/// On a network iOS holds font downloads on (cellular data only, Low Data Mode), the row
/// says so after `waitAfter`, and the download goes on as soon as the network allows it.
/// Offline, it says so too, and after `timeout` it fails as a connection failure.
nonisolated struct FontStallPolicy: Sendable, Hashable {
    enum Verdict: Sendable, Hashable {
        case downloading
        case waiting(FontDownloadWait)
        case failed(FontDownloadFailure)
    }

    /// Without progress for this long on a network iOS holds font downloads on, the row
    /// says what it waits for.
    var waitAfter: Duration
    /// Offline without progress for this long, the download fails.
    var timeout: Duration

    static let standard = FontStallPolicy(waitAfter: .seconds(2), timeout: .seconds(30))

    /// How often a running match is checked.
    var tick: Duration { min(waitAfter, timeout, .seconds(1)) / 2 }

    func verdict(idle: Duration, network: FontNetwork) -> Verdict {
        switch network {
        case .other:
            return .downloading
        case .cellularOnly:
            return idle >= waitAfter ? .waiting(.wifi) : .downloading
        case .lowDataMode:
            return idle >= waitAfter ? .waiting(.lowDataModeOff) : .downloading
        case .offline:
            if idle >= timeout { return .failed(.connection) }
            return idle >= waitAfter ? .waiting(.network) : .downloading
        }
    }

    /// A failure as the network explains it: on cellular data only or in Low Data Mode, iOS
    /// would not download the font; offline, the service's error is the connection's.
    static func failure(_ failure: FontDownloadFailure, on network: FontNetwork) -> FontDownloadFailure {
        switch network {
        case .cellularOnly: .wifiRequired
        case .lowDataMode: .lowDataMode
        case .offline: failure == .other ? .connection : failure
        case .other: failure
        }
    }
}

/// What a shown download's row says besides its ring (decision 32).
nonisolated struct FontDownloadActivity: Sendable, Hashable {
    /// The bytes iOS downloads for the family (`TotalAssetSize`); nil until known.
    var totalBytes: Int64?
    /// An asset is downloading. CoreText counts no bytes until it is done, so the ring
    /// turns meanwhile rather than standing still.
    var isTransferring = false
    /// What the download waits for, when the network keeps iOS from downloading.
    var wait: FontDownloadWait?

    init(totalBytes: Int64? = nil, isTransferring: Bool = false, wait: FontDownloadWait? = nil) {
        self.totalBytes = totalBytes
        self.isTransferring = isTransferring
        self.wait = wait
    }

    mutating func apply(_ event: FontMatchEvent) {
        switch event {
        case .willBeginDownloading:
            isTransferring = true
        case .downloading(let progress):
            if let total = progress.totalBytes, total > 0 { totalBytes = total }
        case .didFinishDownloading, .didMatch, .didFail, .didFinish, .canceled:
            isTransferring = false
        case .querying, .stalled:
            break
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
/// under `-HBFontDownloadFail`.
nonisolated protocol FontMatching: Sendable {
    /// Starts matching the family. `allowsDownload` is asked at `willBeginDownloading`: false
    /// cancels the match there, so nothing is downloaded (the font report's probe; the app
    /// itself always allows it).
    func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch
}

/// Matches a family with `CTFontDescriptorMatchFontDescriptorsWithProgressHandler`, which
/// downloads one of Apple's fonts when it is not on the device and makes it usable in this
/// process (iOS 6; no entitlement). The handler runs on CoreText's private serial queue
/// (iOS 13 and later), off the main thread; it only yields to the stream.
///
/// iOS decides the network: CoreText asks MobileAsset to use cellular data only when a
/// descriptor carries its private `kCTFontAllowCellularDownloadAttribute` (exported in the
/// SDK's CoreText.tbd, declared in no header, documented nowhere), so with the public API a
/// font downloads over Wi-Fi only (decision 32).
nonisolated struct CoreTextFontMatcher: FontMatching {
    #if DEBUG
        /// `-HBFontAllowCellular 1`: adds CoreText's private cellular attribute to the
        /// descriptor, for decision 32's device check. Debug builds only.
        var allowsCellularDownload = false
    #endif

    init() {}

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
        var attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: family]
        #if DEBUG
            if allowsCellularDownload { attributes["CTFontAllowCellularDownloadAttribute" as CFString] = true }
            let trace = FontMatchTrace(family: family)
        #endif
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let started = CTFontDescriptorMatchFontDescriptorsWithProgressHandler([descriptor] as CFArray, nil) { state, progress in
            let parameters = progress as NSDictionary
            #if DEBUG
                trace.log(state, parameters)
            #endif
            // Canceled: false stops CoreText at its next step.
            guard !ended.withLock({ $0 }) else { return false }
            for event in Self.events(for: state, parameters: parameters) {
                switch event {
                case .willBeginDownloading:
                    guard allowsDownload() else {
                        end(.canceled)
                        return false
                    }
                    continuation.yield(event)
                case .didFinish:
                    end(.didFinish)
                default:
                    continuation.yield(event)
                }
            }
            return true
        }
        if !started {
            continuation.yield(.didFail(.other))
            end(.didFinish)
        }
        return FontMatch(events: events, cancel: { end(.canceled) })
    }

    /// The steps for one of CoreText's states and its progress parameters: none for
    /// `didBegin` and states this SDK does not name; the numbers that come with
    /// `willBeginDownloading` and `didFinishDownloading` as a `downloading` step (after and
    /// before it), since CoreText sends no `downloading` while an asset downloads.
    static func events(for state: CTFontDescriptorMatchingState, parameters: NSDictionary) -> [FontMatchEvent] {
        let number = { (key: CFString) in parameters[key as String] as? NSNumber }
        let progress = FontDownloadProgress(
            percent: number(kCTFontDescriptorMatchingPercentage)?.doubleValue,
            downloadedBytes: number(kCTFontDescriptorMatchingTotalDownloadedSize)?.int64Value,
            totalBytes: number(kCTFontDescriptorMatchingTotalAssetSize)?.int64Value)
        switch state {
        case .didBegin:
            return []
        case .willBeginQuerying:
            return [.querying]
        case .stalled:
            return [.stalled]
        case .willBeginDownloading:
            return [.willBeginDownloading, .downloading(progress)]
        case .downloading:
            return [.downloading(progress)]
        case .didFinishDownloading:
            return [.downloading(progress), .didFinishDownloading]
        case .didMatch:
            return [.didMatch]
        case .didFailWithError:
            return [.didFail(failure(for: parameters[kCTFontDescriptorMatchingError as String] as? NSError))]
        case .didFinish:
            return [.didFinish]
        @unknown default:
            return []
        }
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

#if DEBUG
    /// Logs every state of one match with all of its progress parameters (category Fonts),
    /// so a device run can be read (decision 32). Called on CoreText's queue.
    nonisolated final class FontMatchTrace: Sendable {
        private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Fonts")
        private let family: String
        private let started = ContinuousClock.now
        private let count = OSAllocatedUnfairLock(initialState: 0)

        init(family: String) {
            self.family = family
        }

        func log(_ state: CTFontDescriptorMatchingState, _ parameters: NSDictionary) {
            let number = count.withLock { value in
                value += 1
                return value
            }
            let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
            Self.logger.info(
                "Font match \(self.family, privacy: .public) #\(number) +\(milliseconds, format: .fixed(precision: 0)) ms \(Self.name(of: state), privacy: .public) \(Self.describe(parameters), privacy: .public)"
            )
        }

        static func name(of state: CTFontDescriptorMatchingState) -> String {
            switch state {
            case .didBegin: "didBegin"
            case .didFinish: "didFinish"
            case .willBeginQuerying: "willBeginQuerying"
            case .stalled: "stalled"
            case .willBeginDownloading: "willBeginDownloading"
            case .downloading: "downloading"
            case .didFinishDownloading: "didFinishDownloading"
            case .didMatch: "didMatch"
            case .didFailWithError: "didFailWithError"
            @unknown default: "state \(state.rawValue)"
            }
        }

        /// Every parameter, sorted by key, without CoreText's common prefix: numbers as they
        /// are, errors with their domain, code, description and underlying errors, and
        /// descriptors by name (six at most).
        static func describe(_ parameters: NSDictionary) -> String {
            let parts = parameters.map { key, value -> String in
                let name = String(describing: key).replacingOccurrences(of: "CTFontDescriptorMatching", with: "")
                return "\(name)=\(describe(value: value))"
            }
            return parts.isEmpty ? "(no parameters)" : parts.sorted().joined(separator: " ")
        }

        private static func describe(value: Any) -> String {
            let object = value as AnyObject
            if let number = object as? NSNumber { return number.stringValue }
            if CFGetTypeID(object) == CFErrorGetTypeID(), let error = object as? NSError { return describe(error: error) }
            if CFGetTypeID(object) == CTFontDescriptorGetTypeID() { return describe(descriptor: object as! CTFontDescriptor) }
            if let array = object as? NSArray {
                let shown = array.prefix(6).map { describe(value: $0) }
                return "[\(shown.joined(separator: ", "))\(array.count > 6 ? ", +\(array.count - 6)" : "")]"
            }
            return String(describing: object)
        }

        private static func describe(error: NSError) -> String {
            var text = "\(error.domain) \(error.code) “\(error.localizedDescription)”"
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
                text += " (underlying: \(describe(error: underlying)))"
            }
            return text
        }

        private static func describe(descriptor: CTFontDescriptor) -> String {
            let name = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
            let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String
            return [family, name].compactMap(\.self).joined(separator: "/")
        }
    }
#endif

/// The device's network path as the fonts need it (`FontNetwork`). It only names what a
/// download that makes no progress waits for and how a failure reads; it gates nothing
/// (decision 34: HereBook starts a font download on any network).
nonisolated final class FontPathMonitor: Sendable {
    static let shared = FontPathMonitor()

    private let monitor = NWPathMonitor()
    private let path = OSAllocatedUnfairLock<FontNetwork?>(initialState: nil)

    private init() {
        monitor.pathUpdateHandler = { [path] update in
            let network: FontNetwork =
                if update.status != .satisfied {
                    .offline
                } else if update.usesInterfaceType(.cellular), !update.usesInterfaceType(.wifi), !update.usesInterfaceType(.wiredEthernet) {
                    .cellularOnly
                } else if update.isConstrained {
                    .lowDataMode
                } else {
                    .other
                }
            path.withLock { $0 = network }
        }
        monitor.start(queue: DispatchQueue(label: "com.chrisyuanzhong.HereBook.FontPathMonitor", qos: .utility))
    }

    /// `.other` until the first path is known.
    var network: FontNetwork { path.withLock { $0 ?? .other } }
}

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
        if registered.contains(family) || matched.contains(family) { return .onDevice }
        return downloads[family] ?? .notDownloaded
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
