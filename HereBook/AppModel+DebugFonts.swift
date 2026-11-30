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
/// | `-HBFontReport 1` | Right after the launch: logs what the process can see (every `UIFont.familyNames` family with its Chinese language tags, PingFang SC / TC, the PostScript names the system font relies on, and each catalog family's state) and writes it to Library/Caches/font-report.txt. |
/// | `-HBFontReport probe` | The same, then matches each catalog family not on the device and cancels at `willBeginDownloading`: "downloadable", "on the device" (matched without a download) or "unknown". Only Apple's font catalog is contacted; nothing is downloaded. |
/// | `-HBFontDownloadFail 1` | Before the launch: every font match shows about 4 s of progress, then fails as a connection failure (Cancel Download, and the download's failure alert); nothing is contacted. |
enum DebugFonts {
    private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "FontReport")

    /// The matcher `-HBFontDownloadFail 1` asks for; nil for CoreText's.
    static func matcher(_ defaults: UserDefaults) -> (any FontMatching)? {
        defaults.bool(forKey: "HBFontDownloadFail") ? FailingFontMatcher() : nil
    }

    /// `-HBFontReport 1|probe`.
    static func reportIfAsked(_ defaults: UserDefaults) async {
        guard let mode = defaults.string(forKey: "HBFontReport"), mode == "1" || mode == "probe" else { return }
        var lines = await report()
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

/// Every match fails as a connection failure after about 4 s of progress
/// (`-HBFontDownloadFail 1`).
private nonisolated struct FailingFontMatcher: FontMatching {
    func match(family: String, allowsDownload: @escaping @Sendable () -> Bool) -> FontMatch {
        let (events, continuation) = AsyncStream.makeStream(of: FontMatchEvent.self)
        // About 4 s of progress before the failure, so Cancel Download can be tried too.
        let task = Task {
            continuation.yield(.willBeginDownloading)
            for percent in [8.0, 21, 34, 47] {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                continuation.yield(.downloading(percent: percent))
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
