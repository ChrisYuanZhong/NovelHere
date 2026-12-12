#if DEBUG
import CoreText
import Foundation
import OSLog
import UIKit
import os

/// The fonts' harnesses (design-2 §5.2), debug builds only:
///
/// | Argument | Effect |
/// |---|---|
/// | `-NHFontReport 1` | Right after the launch: logs what the process can see (every `UIFont.familyNames` family with its Chinese language tags, PingFang SC / TC, the PostScript names the system font relies on, and each catalog family's state, then the families remembered for the launch's matches and the reader's family they start with, decision 79) and writes it to Library/Caches/font-report.txt. The launch's catalog probe may still be under way. |
/// | `-NHFontReport probe` | The same, then matches each catalog family not on the device and cancels at `willBeginDownloading`: "downloadable", "on the device" (matched without a download) or "unknown". Only Apple's font catalog is contacted; nothing is downloaded. |
/// | `-NHFontDownloadFail 1` | Before the launch: every font match shows about 4 s of progress, then fails as a connection failure (Cancel Download, and the download's failure alert); nothing is contacted. |
/// | `-NHFontDownloadFail stall` | Before the launch: every font match begins a 12.5 MB download, then sends only `stalled` every 0.5 s and never ends, as CoreText does while iOS holds a download (with `-NHFontNetwork`: the row's waiting line); nothing is contacted. |
/// | `-NHFontNetwork cellular\|lowdata\|offline` | Before the launch: the fonts see that network instead of the real one (what a row that makes no progress waits for, how a failure reads, the offline timeout); the real network is untouched. |
/// | `-NHFontAllowCellular 1` | Before the launch: each match adds CoreText's private `CTFontAllowCellularDownloadAttribute` to its descriptor (decision 32's device check: CoreText then logs "downloadOptions.allowsCellularAccess = true" and nsurlsessiond applies allowsCellularAccess=1), and a cellular-only network no longer counts as one iOS holds downloads on. Debug builds only. |
/// | `-NHDownloadFont <family>[,<family>…]` | Right after the font report: starts a download of each named catalog family as a tap on its row would (all at once; the font is chosen when it arrives unless another was chosen meanwhile). |
enum DebugFonts {
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "FontReport")

    /// The font downloader the launch arguments ask for (`-NHFontDownloadFail`,
    /// `-NHFontNetwork`, `-NHFontAllowCellular`).
    static func downloader(_ defaults: UserDefaults) -> FontDownloader {
        let matcher: any FontMatching =
            switch defaults.string(forKey: "NHFontDownloadFail") {
            case "1": ScriptedFailureFontMatcher(stalls: false)
            case "stall": ScriptedFailureFontMatcher(stalls: true)
            default: coreTextMatcher(defaults)
            }
        let fake: FontNetwork? =
            switch defaults.string(forKey: "NHFontNetwork") {
            case "cellular": .cellularOnly
            case "lowdata": .lowDataMode
            case "offline": .offline
            default: nil
            }
        if let fake { logger.info("Fonts see the network as \(String(describing: fake), privacy: .public) (-NHFontNetwork)") }
        let allowsCellular = defaults.bool(forKey: "NHFontAllowCellular")
        return FontDownloader(
            matcher: matcher,
            network: {
                let network = fake ?? FontPathMonitor.shared.network
                return allowsCellular && network == .cellularOnly ? .other : network
            },
            memory: .defaults(defaults))
    }

    private static func coreTextMatcher(_ defaults: UserDefaults) -> CoreTextFontMatcher {
        var matcher = CoreTextFontMatcher()
        matcher.allowsCellularDownload = defaults.bool(forKey: "NHFontAllowCellular")
        if matcher.allowsCellularDownload { logger.info("Font matches ask CoreText for cellular data (-NHFontAllowCellular)") }
        return matcher
    }

    /// `-NHDownloadFont <family>[,<family>…]`: each catalog family's download, as a tap.
    static func downloadIfAsked(_ defaults: UserDefaults, model: AppModel) {
        guard let list = defaults.string(forKey: "NHDownloadFont") else { return }
        for family in list.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !family.isEmpty {
            guard AppleChineseFonts.font(family: family) != nil else {
                logger.error("-NHDownloadFont: \(family, privacy: .public) is not in the catalog")
                continue
            }
            logger.info("-NHDownloadFont: \(family, privacy: .public)")
            model.downloadFont(family)
        }
    }

    /// `-NHFontReport 1|probe`.
    static func reportIfAsked(_ defaults: UserDefaults, remembered: Set<String>, readerFamily: String?) async {
        guard let mode = defaults.string(forKey: "NHFontReport"), mode == "1" || mode == "probe" else { return }
        var lines = await report()
        lines.append("Remembered (decision 79): \(remembered.isEmpty ? "none" : remembered.sorted().joined(separator: ", "))")
        lines.append("Reader's family kept for the launch (decision 79): \(readerFamily ?? "none")")
        if mode == "probe" { lines += await probe() }
        for line in lines { logger.info("\(line, privacy: .public)") }
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? lines.joined(separator: "\n").appending("\n")
                .write(to: caches.appendingPathComponent("font-report.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// What the process sees now, without the network.
    private static func report() async -> [String] {
        var lines = ["Font report (\(UIDevice.current.systemName) \(UIDevice.current.systemVersion), \(Locale.preferredLanguages.prefix(3).joined(separator: ", ")))"]
        let families = UIFont.familyNames.sorted()
        lines.append("UIFont.familyNames: \(families.count) families")
        for family in families {
            let tags = chineseTags(of: family)
            lines.append("  \(family)\(tags.isEmpty ? "" : " [\(tags.joined(separator: " "))]")")
        }
        let listed = Set(families)
        lines.append("PingFang SC listed: \(listed.contains("PingFang SC")); PingFang TC listed: \(listed.contains("PingFang TC"))")
        for name in ["PingFangSC-Regular", "PingFangTC-Regular"] {
            let font = CTFontCreateWithName(name as CFString, 17, nil)
            let resolved = CTFontCopyPostScriptName(font) as String
            lines.append("CTFontCreateWithName(\(name)) -> \(resolved)\(resolved == name ? " (resolves)" : " (falls back)")")
        }
        lines.append("Catalog (\(AppleChineseFonts.all.count) families):")
        for font in AppleChineseFonts.all {
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: font.family] as CFDictionary)
            let downloaded = CTFontDescriptorCopyAttribute(descriptor, kCTFontDownloadedAttribute) as? Bool
            lines.append(
                "  \(font.family) (\(font.script)): listed \(listed.contains(font.family)), kCTFontDownloadedAttribute \(downloaded.map(String.init) ?? "nil")"
            )
        }
        return lines
    }

    /// Each catalog family not on the device, matched with no download allowed, one at a
    /// time (30 s each at most).
    private static func probe() async -> [String] {
        var lines = ["Probe (matches canceled at willBeginDownloading; nothing downloaded):"]
        let listed = Set(UIFont.familyNames)
        let matcher = CoreTextFontMatcher()
        for font in AppleChineseFonts.all where !listed.contains(font.family) {
            // Asked at willBeginDownloading only: the catalog has the family to download.
            let askedToDownload = OSAllocatedUnfairLock(initialState: false)
            let match = matcher.match(family: font.family) {
                askedToDownload.withLock { $0 = true }
                return false
            }
            let timeout = Task {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { match.cancel() }
            }
            var events: [FontMatchEvent] = []
            for await event in match.events { events.append(event) }
            timeout.cancel()
            let verdict =
                if events.contains(.didMatch) {
                    "on the device"
                } else if askedToDownload.withLock({ $0 }) {
                    "downloadable"
                } else {
                    "unknown"
                }
            lines.append("  \(font.family): \(verdict) [\(events.map { String(describing: $0) }.joined(separator: ", "))]")
        }
        return lines
    }

    /// The Chinese language tags the family's regular face supports.
    private static func chineseTags(of family: String) -> [String] {
        let face = UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: family]), size: 17)
        let font = CTFontCreateWithName(face.fontName as CFString, 17, nil)
        let languages = CTFontCopySupportedLanguages(font) as? [String] ?? []
        return languages.filter { $0 == "zh" || $0.hasPrefix("zh-") }.sorted()
    }
}

/// A scripted match with no network (`-NHFontDownloadFail 1|stall`): about 4 s of progress
/// and then a connection failure; or the start of a 12.5 MB download and then only `stalled`
/// every 0.5 s with no end, as CoreText does while iOS holds a download. A match that refuses
/// the download ends before it, as if the font were not on the device.
private nonisolated struct ScriptedFailureFontMatcher: FontMatching {
    let stalls: Bool

    func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch {
        let (events, continuation) = AsyncStream.makeStream(of: FontMatchEvent.self)
        let stalls = stalls
        let task = Task {
            let total: Int64 = 12_500_000
            continuation.yield(.querying)
            // A match that refuses the download (the launch's of a remembered family) ends
            // here, as CoreText's does.
            guard allowsDownload() else {
                continuation.yield(.canceled)
                continuation.finish()
                return
            }
            continuation.yield(.willBeginDownloading)
            continuation.yield(.downloading(FontDownloadProgress(downloadedBytes: 0, totalBytes: total)))
            if stalls {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    continuation.yield(.stalled)
                }
                return
            }
            for percent in [8.0, 21, 34, 47] {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                continuation.yield(
                    .downloading(FontDownloadProgress(percent: percent, downloadedBytes: Int64(Double(total) * percent / 100), totalBytes: total)))
            }
            guard !Task.isCancelled else { return }
            continuation.yield(.didFail(.connection))
            continuation.yield(.didFinish)
            continuation.finish()
        }
        return FontMatch(
            events: events,
            cancel: {
                task.cancel()
                continuation.yield(.canceled)
                continuation.finish()
            })
    }
}
#endif
