import CoreText
import Foundation
import Testing
import os
@testable import HereBook

/// Apple's downloadable fonts in the reader (design-2 §5.4): the launch's activation of a
/// chosen catalog family (no network when the asset is on the device; a purged one
/// downloaded again on any network, decision 34), a download on a tap with Cancel and its
/// failures, what a download that makes no progress says and does (decision 32), and the
/// list read again when the fonts change.
@MainActor
struct FontActivationTests {
    /// What CoreText would do for a family, scripted.
    nonisolated enum Script: Sendable, Equatable {
        /// The asset is on the device: a match with no download.
        case onDevice
        /// Purged or never downloaded: a download.
        case downloads
        /// The download fails.
        case fails(FontDownloadFailure)
        /// The download begins, reaches half, and then nothing comes.
        case stalls
        /// The download begins, reaches half, and then repeats the same numbers every 10 ms.
        case repeats
        /// The download begins, reaches half, and then reports `stalled` every 10 ms (what
        /// CoreText does while an asset downloads, and while iOS holds it).
        case reportsStalls
    }

    /// The families the system lists, and what the matcher was asked; shared with the
    /// matcher's queue.
    nonisolated final class Device: Sendable {
        let families = OSAllocatedUnfairLock<[String]>(initialState: ["Helvetica", "PingFang SC"])
        let askedToDownload = OSAllocatedUnfairLock(initialState: false)
        let canceled = OSAllocatedUnfairLock(initialState: false)
        /// Until opened, a download waits at the start of its match (before the download).
        let gate = OSAllocatedUnfairLock(initialState: true)
    }

    nonisolated struct ScriptedMatcher: FontMatching {
        let script: Script
        let device: Device

        func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch {
            let (events, continuation) = AsyncStream.makeStream(of: FontMatchEvent.self)
            let device = device
            let script = script
            let task = Task {
                continuation.yield(.querying)
                while !device.gate.withLock({ $0 }) {
                    try? await Task.sleep(for: .milliseconds(5))
                    if Task.isCancelled { return }
                }
                let half = FontMatchEvent.downloading(FontDownloadProgress(percent: 50, downloadedBytes: 50, totalBytes: 100))
                switch script {
                case .onDevice:
                    break
                case .downloads, .fails, .stalls, .repeats, .reportsStalls:
                    device.askedToDownload.withLock { $0 = true }
                    guard allowsDownload() else {
                        continuation.yield(.canceled)
                        continuation.finish()
                        return
                    }
                    continuation.yield(.willBeginDownloading)
                    continuation.yield(half)
                }
                switch script {
                case .onDevice, .downloads:
                    device.families.withLock { $0.append(family) }
                    continuation.yield(.didMatch)
                case .fails(let failure):
                    continuation.yield(.didFail(failure))
                case .stalls:
                    try? await Task.sleep(for: .seconds(30))
                    return
                case .repeats, .reportsStalls:
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(10))
                        continuation.yield(script == .repeats ? half : .stalled)
                    }
                    return
                }
                continuation.yield(.didFinish)
                continuation.finish()
            }
            return FontMatch(
                events: events,
                cancel: {
                    device.canceled.withLock { $0 = true }
                    task.cancel()
                    continuation.yield(.canceled)
                    continuation.finish()
                })
        }
    }

    private func downloader(
        _ script: Script, device: Device, network: FontNetwork = .other,
        notifications: NotificationCenter = NotificationCenter(),
        policy: FontStallPolicy = FontStallPolicy(waitAfter: .seconds(10), timeout: .seconds(30))
    ) -> FontDownloader {
        FontDownloader(
            matcher: ScriptedMatcher(script: script, device: device),
            familyNames: { device.families.withLock { $0 } },
            network: { network },
            notifications: notifications,
            stallPolicy: policy)
    }

    /// Says it waits after 40 ms without progress; offline, fails after 150 ms.
    private let quickPolicy = FontStallPolicy(waitAfter: .milliseconds(40), timeout: .milliseconds(150))

    // MARK: - At launch

    @Test func aChosenFamilyOnTheDeviceIsMatchedWithoutTheNetwork() async {
        let device = Device()
        let fonts = downloader(.onDevice, device: device, network: .cellularOnly)
        #expect(fonts.state(of: "Yuppy SC") == .notDownloaded)
        let generation = fonts.generation
        #expect(await fonts.activate("Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
        #expect(fonts.registered.contains("Yuppy SC"))
        #expect(fonts.generation > generation)
        #expect(!device.askedToDownload.withLock { $0 })
        #expect(fonts.activating.isEmpty)
        #expect(fonts.downloads.isEmpty)
    }

    /// Decision 34: no gating by the kind of network, cellular data included.
    @Test func aPurgedFamilyIsDownloadedAgainOnAnyNetwork() async {
        for network: FontNetwork in [.other, .cellularOnly] {
            let device = Device()
            let fonts = downloader(.downloads, device: device, network: network)
            #expect(await fonts.activate("Yuppy SC"))
            #expect(device.askedToDownload.withLock { $0 })
            #expect(fonts.state(of: "Yuppy SC") == .onDevice)
            #expect(fonts.failure == nil)
        }
    }

    /// Once the activation downloads, the font list shows it, and the reader's font is not
    /// on the device meanwhile.
    @Test func anActivationThatDownloadsIsShown() async throws {
        let device = Device()
        let fonts = downloader(.stalls, device: device)
        let activation = Task { await fonts.activate("Libian SC") }
        try await waitUntil { fonts.state(of: "Libian SC") == .downloading(0.5) }
        #expect(fonts.activating.isEmpty)
        fonts.cancel("Libian SC")
        #expect(await activation.value == false)
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
        #expect(fonts.failure == nil)
    }

    /// A tap on the row while the launch is still matching shows that match, and its
    /// failure shows the alert.
    @Test func aTapDuringTheActivationShowsIt() async throws {
        let device = Device()
        device.gate.withLock { $0 = false }
        let fonts = downloader(.fails(.other), device: device)
        let activation = Task { await fonts.activate("Libian SC") }
        try await waitUntil { fonts.activating.contains("Libian SC") }
        #expect(await fonts.download("Libian SC") == false)
        #expect(fonts.state(of: "Libian SC") == .downloading(0))
        #expect(fonts.activating.isEmpty)
        device.gate.withLock { $0 = true }
        #expect(await activation.value == false)
        #expect(fonts.failure?.reason == .other)
        #expect(fonts.downloads.isEmpty)
    }

    @Test func aFamilyAlreadyListedIsNotMatched() async {
        let device = Device()
        let fonts = downloader(.stalls, device: device)
        #expect(await fonts.activate("PingFang SC"))
        #expect(!device.askedToDownload.withLock { $0 })
    }

    // MARK: - The list

    @Test func aFontsChangedNotificationRefreshesTheList() async throws {
        let device = Device()
        let center = NotificationCenter()
        let fonts = downloader(.onDevice, device: device, notifications: center)
        let generation = fonts.generation
        device.families.withLock { $0.append("Libian SC") }
        center.post(name: Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String), object: nil)
        try await waitUntil { fonts.generation > generation }
        #expect(fonts.registered.contains("Libian SC"))
        #expect(fonts.state(of: "Libian SC") == .onDevice)
    }

    // MARK: - A download on a tap

    @Test func aDownloadEndsOnTheDevice() async {
        let device = Device()
        let fonts = downloader(.downloads, device: device, network: .cellularOnly)
        // The tap's download ignores the network: the user asked for it.
        #expect(await fonts.download("Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.activity.isEmpty)
    }

    @Test func cancelLeavesNoTrace() async throws {
        let device = Device()
        let fonts = downloader(.stalls, device: device)
        let download = Task { await fonts.download("Libian SC") }
        try await waitUntil { fonts.state(of: "Libian SC") == .downloading(0.5) }
        fonts.cancel("Libian SC")
        #expect(await download.value == false)
        #expect(device.canceled.withLock { $0 })
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
        #expect(fonts.failure == nil)
    }

    /// Offline, no progress for the timeout fails as the connection.
    @Test func offlineNoProgressIsAConnectionFailure() async {
        let device = Device()
        let fonts = downloader(.stalls, device: device, network: .offline, policy: quickPolicy)
        #expect(await fonts.download("Libian SC") == false)
        #expect(fonts.failure?.family == "Libian SC")
        #expect(fonts.failure?.reason == .connection)
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
    }

    /// Steps that repeat the same numbers, or stalls, are not progress: offline, they do not
    /// put the timeout off (before, each step did).
    @Test func repeatsAndStallsAreNoProgress() async {
        for script: Script in [.repeats, .reportsStalls] {
            let device = Device()
            let fonts = downloader(script, device: device, network: .offline, policy: quickPolicy)
            #expect(await fonts.download("Libian SC") == false)
            #expect(fonts.failure?.reason == .connection)
            #expect(device.canceled.withLock { $0 })
        }
    }

    /// Decision 32: on Wi-Fi a download that sends only stalls is iOS downloading an asset
    /// (CoreText counts no bytes until it is done). It is not canceled (before, 30 s without
    /// a step canceled it as a connection failure); its row gives the size and no wait; it
    /// ends when iOS ends it or the user cancels.
    @Test func onWiFiStallsAreADownloadUnderWay() async throws {
        let device = Device()
        let fonts = downloader(.reportsStalls, device: device, network: .other, policy: quickPolicy)
        let download = Task { await fonts.download("Libian SC") }
        try await waitUntil { fonts.activity["Libian SC"]?.isTransferring == true }
        try await Task.sleep(for: .milliseconds(400))
        #expect(fonts.state(of: "Libian SC") == .downloading(0.5))
        #expect(fonts.activity["Libian SC"] == FontDownloadActivity(totalBytes: 100, isTransferring: true))
        #expect(!device.canceled.withLock { $0 })
        fonts.cancel("Libian SC")
        #expect(await download.value == false)
        #expect(fonts.failure == nil)
        #expect(fonts.activity.isEmpty)
    }

    /// On cellular data only, iOS holds the download for Wi-Fi; in Low Data Mode, until it is
    /// off: the row says so, and the download waits (no timeout) until the user cancels.
    @Test func whereIOSHoldsTheDownloadTheRowSaysSo() async throws {
        let cases: [(FontNetwork, FontDownloadWait)] = [(.cellularOnly, .wifi), (.lowDataMode, .lowDataModeOff)]
        for (network, wait) in cases {
            let device = Device()
            let fonts = downloader(.reportsStalls, device: device, network: network, policy: quickPolicy)
            let download = Task { await fonts.download("Libian SC") }
            try await waitUntil { fonts.activity["Libian SC"]?.wait == wait }
            try await Task.sleep(for: .milliseconds(400))
            #expect(fonts.state(of: "Libian SC") == .downloading(0.5))
            #expect(!device.canceled.withLock { $0 })
            fonts.cancel("Libian SC")
            #expect(await download.value == false)
            #expect(fonts.failure == nil)
            #expect(fonts.activity.isEmpty)
        }
    }

    @Test func failuresAreReported() async {
        let device = Device()
        let offline = downloader(.fails(.connection), device: device)
        #expect(await offline.download("Libian SC") == false)
        #expect(offline.failure?.reason == .connection)
        let service = downloader(.fails(.other), device: device)
        #expect(await service.download("Libian SC") == false)
        #expect(service.failure?.reason == .other)
        // A service error while the device is offline is the connection's.
        let noPath = downloader(.fails(.other), device: device, network: .offline)
        #expect(await noPath.download("Libian SC") == false)
        #expect(noPath.failure?.reason == .connection)
        // Any failure on cellular data only or in Low Data Mode: iOS would not download.
        for failure: FontDownloadFailure in [.connection, .other, .notFound] {
            let cellular = downloader(.fails(failure), device: device, network: .cellularOnly)
            #expect(await cellular.download("Libian SC") == false)
            #expect(cellular.failure?.reason == .wifiRequired)
            let lowData = downloader(.fails(failure), device: device, network: .lowDataMode)
            #expect(await lowData.download("Libian SC") == false)
            #expect(lowData.failure?.reason == .lowDataMode)
        }
    }

    // MARK: - The catalog and the sections

    @Test func theCatalog() {
        #expect(AppleChineseFonts.simplified.count == 16)
        #expect(AppleChineseFonts.traditional.count == 17)
        #expect(Set(AppleChineseFonts.all.map(\.family)).count == AppleChineseFonts.all.count)
        #expect(AppleChineseFonts.font(family: "Yuppy SC")?.script == .simplified)
        #expect(AppleChineseFonts.font(family: "Kaiti TC")?.script == .traditional)
        // Not in the iOS 27 catalog (the probe).
        #expect(AppleChineseFonts.font(family: "BiauKai") == nil)
        #expect(AppleChineseFonts.font(family: "Helvetica") == nil)
    }

    @Test func aFamilysScriptFromItsLanguages() {
        #expect(InstalledFontFamily.script(languages: ["en", "fr"]) == nil)
        #expect(InstalledFontFamily.script(languages: ["zh-Hans", "en"]) == .simplified)
        #expect(InstalledFontFamily.script(languages: ["zh-Hant"]) == .traditional)
        #expect(InstalledFontFamily.script(languages: ["zh-TW"]) == .traditional)
        #expect(InstalledFontFamily.script(languages: ["zh-HK", "zh"]) == .traditional)
        #expect(InstalledFontFamily.script(languages: ["zh"]) == .simplified)
        // Both: under Simplified.
        #expect(InstalledFontFamily.script(languages: ["zh-Hans", "zh-Hant"]) == .simplified)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
