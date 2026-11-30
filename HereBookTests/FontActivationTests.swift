import CoreText
import Foundation
import Testing
import os
@testable import HereBook

/// Apple's downloadable fonts in the reader (design-2 §5.4): the launch's activation of a
/// chosen catalog family (no network when the asset is on the device; a purged one
/// downloaded again only on an unconstrained path, else Not Downloaded), a download on a tap
/// with Cancel and its failures, and the list read again when the fonts change.
@MainActor
struct FontActivationTests {
    /// What CoreText would do for a family, scripted.
    nonisolated enum Script: Sendable {
        /// The asset is on the device: a match with no download.
        case onDevice
        /// Purged or never downloaded: a download when allowed.
        case downloads
        /// The download fails.
        case fails(FontDownloadFailure)
        /// The download begins and then nothing comes.
        case stalls
    }

    /// The families the system lists, and what the matcher was asked; shared with the
    /// matcher's queue.
    nonisolated final class Device: Sendable {
        let families = OSAllocatedUnfairLock<[String]>(initialState: ["Helvetica", "PingFang SC"])
        let askedToDownload = OSAllocatedUnfairLock(initialState: false)
        let canceled = OSAllocatedUnfairLock(initialState: false)
    }

    nonisolated struct ScriptedMatcher: FontMatching {
        let script: Script
        let device: Device

        func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch {
            let (events, continuation) = AsyncStream.makeStream(of: FontMatchEvent.self)
            let device = device
            let script = script
            let task = Task {
                switch script {
                case .onDevice:
                    break
                case .downloads, .fails, .stalls:
                    device.askedToDownload.withLock { $0 = true }
                    guard allowsDownload() else {
                        continuation.yield(.canceled)
                        continuation.finish()
                        return
                    }
                    continuation.yield(.willBeginDownloading)
                    continuation.yield(.downloading(percent: 50))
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
        _ script: Script, device: Device, unconstrained: Bool = false, online: Bool = true,
        notifications: NotificationCenter = NotificationCenter(), timeout: Duration = .seconds(30)
    ) -> FontDownloader {
        FontDownloader(
            matcher: ScriptedMatcher(script: script, device: device),
            familyNames: { device.families.withLock { $0 } },
            unconstrainedPath: { unconstrained },
            isOnline: { online },
            notifications: notifications,
            noProgressTimeout: timeout)
    }

    // MARK: - At launch

    @Test func aChosenFamilyOnTheDeviceIsMatchedWithoutTheNetwork() async {
        let device = Device()
        let fonts = downloader(.onDevice, device: device, unconstrained: false)
        #expect(fonts.state(of: "Yuppy SC") == .notDownloaded)
        let generation = fonts.generation
        #expect(await fonts.activate("Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
        #expect(fonts.registered.contains("Yuppy SC"))
        #expect(fonts.generation > generation)
        #expect(!device.askedToDownload.withLock { $0 })
        #expect(fonts.activating.isEmpty)
    }

    @Test func aPurgedFamilyIsNotDownloadedOnAConstrainedPath() async {
        let device = Device()
        let fonts = downloader(.downloads, device: device, unconstrained: false)
        #expect(await fonts.activate("Yuppy SC") == false)
        // Canceled at willBeginDownloading: asked, nothing downloaded.
        #expect(device.askedToDownload.withLock { $0 })
        #expect(fonts.state(of: "Yuppy SC") == .notDownloaded)
        #expect(!fonts.registered.contains("Yuppy SC"))
        #expect(fonts.downloads.isEmpty)
        #expect(fonts.failure == nil)
        #expect(fonts.activating.isEmpty)
    }

    @Test func aPurgedFamilyIsDownloadedAgainOnAnUnconstrainedPath() async {
        let device = Device()
        let fonts = downloader(.downloads, device: device, unconstrained: true)
        #expect(await fonts.activate("Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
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
        let fonts = downloader(.downloads, device: device)
        // The tap's download ignores the path: the user asked for it.
        #expect(await fonts.download("Yuppy SC"))
        #expect(fonts.state(of: "Yuppy SC") == .onDevice)
        #expect(fonts.downloads.isEmpty)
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

    @Test func noProgressIsAConnectionFailure() async {
        let device = Device()
        let fonts = downloader(.stalls, device: device, timeout: .milliseconds(150))
        #expect(await fonts.download("Libian SC") == false)
        #expect(fonts.failure?.family == "Libian SC")
        #expect(fonts.failure?.reason == .connection)
        #expect(fonts.state(of: "Libian SC") == .notDownloaded)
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
        let noPath = downloader(.fails(.other), device: device, online: false)
        #expect(await noPath.download("Libian SC") == false)
        #expect(noPath.failure?.reason == .connection)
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
