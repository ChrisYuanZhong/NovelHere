import Foundation

// The values of Apple's font downloads (design-2 §5.3–§5.4, decision 32): why one failed,
// how far it got, the steps of a match, a family's state, the network it waits for, and the
// stall policy; and what matches a family (`FontMatching`), which `CoreTextFontMatcher` is in
// the app. `FontDownloader` keeps them per family for the font list.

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
    /// An asset is downloading. CoreText counts no bytes until it is done, so the row's
    /// size line ("Downloading 43.7 MB…") says meanwhile that a file is on its way.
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
/// under `-NHFontDownloadFail`.
nonisolated protocol FontMatching: Sendable {
    /// Starts matching the family. `allowsDownload` is asked at `willBeginDownloading`: false
    /// cancels the match there, so nothing is downloaded (the font report's probe; the app
    /// itself always allows it).
    func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch
}
