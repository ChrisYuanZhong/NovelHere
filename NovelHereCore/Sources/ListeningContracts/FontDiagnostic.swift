import Foundation

/// One match of one of Apple's downloadable fonts (decision 79): its start and its end, so a
/// device report shows whether a launch made the fonts downloaded before usable again, which
/// ones iOS removed, and what a download did; and the end of the launch's catalog probe.
/// Numbers and enums only: a family is its code in the app's font catalog (`family`), never
/// its name.
public struct FontDiagnostic: Sendable, Equatable, Codable {
    public enum Event: String, Sendable, Hashable, Codable, CaseIterable {
        case matchStarted
        /// `outcome` says how it ended.
        case matchEnded
        /// The launch's catalog probe ended (`probed`, `found`, `milliseconds`). Its matches
        /// log only an end other than `neededDownload`, and no start.
        case probeEnded
    }

    /// Why the match ran.
    public enum Trigger: String, Sendable, Hashable, Codable, CaseIterable {
        /// At launch, for the reader's font: downloaded again on any network when iOS removed
        /// it (decision 34).
        case launchReaderFont
        /// At launch, for a family NovelHere made usable on this device before, with the
        /// download refused.
        case launchRemembered
        /// A tap on its row in the font list.
        case tap
        /// At launch, after the reader's font, for an Apple download neither remembered nor
        /// usable, with the download refused: one on the device (downloaded before NovelHere
        /// remembered its fonts, or by another app) is made usable and remembered.
        case launchProbe
    }

    public enum Outcome: String, Sendable, Hashable, Codable, CaseIterable {
        /// Usable, from the asset on the device: no download.
        case onDevice
        /// Usable after a download.
        case downloaded
        /// Not on the device (iOS removed it) and the download refused: forgotten, and its
        /// row shows the download icon.
        case neededDownload
        /// `failure` says why.
        case failed
        /// Cancel Download.
        case canceled
    }

    /// Why a match failed (the app's `FontDownloadFailure`).
    public enum Failure: String, Sendable, Hashable, Codable, CaseIterable {
        case connection, wifiRequired, lowDataMode, notFound, other
    }

    /// The network as the fonts saw it (the app's `FontNetwork`).
    public enum Network: String, Sendable, Hashable, Codable, CaseIterable {
        case offline, cellularOnly, lowDataMode, other
    }

    public var event: Event
    /// The family's code in the app's font catalog (`AppleChineseFonts.diagnosticCode`): 1
    /// and up for Apple's families, 0 for any other family.
    public var family: Int
    public var trigger: Trigger
    public var network: Network
    public var outcome: Outcome?
    public var failure: Failure?
    /// `matchEnded`: since `matchStarted`, on the app's clock.
    public var milliseconds: Int?
    /// `matchEnded` after a download: the bytes of the family's assets, when CoreText gave
    /// them.
    public var bytes: Int64?
    /// `probeEnded`: the downloads the probe matched.
    public var probed: Int?
    /// `probeEnded`: those of them on the device (each also has its `matchEnded`).
    public var found: Int?

    public init(
        _ event: Event, family: Int, trigger: Trigger, network: Network, outcome: Outcome? = nil,
        failure: Failure? = nil, milliseconds: Int? = nil, bytes: Int64? = nil, probed: Int? = nil,
        found: Int? = nil
    ) {
        self.event = event
        self.family = family
        self.trigger = trigger
        self.network = network
        self.outcome = outcome
        self.failure = failure
        self.milliseconds = milliseconds.map { max(0, $0) }
        self.bytes = bytes
        self.probed = probed.map { max(0, $0) }
        self.found = found.map { max(0, $0) }
    }
}
