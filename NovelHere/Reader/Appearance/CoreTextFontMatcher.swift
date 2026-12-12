import CoreText
import Foundation
import OSLog
import os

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
        /// `-NHFontAllowCellular 1`: adds CoreText's private cellular attribute to the
        /// descriptor, for decision 32's device check. Debug builds only.
        var allowsCellularDownload = false
    #endif

    init() {}

    private static let starts = DispatchQueue(label: "com.chriszhong.NovelHere.FontMatch", qos: .userInitiated)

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
        #if DEBUG
            let allowsCellularDownload = allowsCellularDownload
            let trace = FontMatchTrace(family: family)
        #endif
        // Started off the caller's thread, so that no match, the launch's included, does its
        // work on the main actor (decision 79); the steps come on CoreText's queue anyway. In
        // the order asked: CoreText runs them one after another.
        Self.starts.async {
            var attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: family]
            #if DEBUG
                if allowsCellularDownload { attributes["CTFontAllowCellularDownloadAttribute" as CFString] = true }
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
        private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Fonts")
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
