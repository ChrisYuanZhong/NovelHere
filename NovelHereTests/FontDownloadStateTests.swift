import CoreText
import Foundation
import Testing
@testable import NovelHere

/// A family's state through the steps of a match (design-2 §5.4: `FontDownloadState.apply`),
/// including cancel and failure; how CoreText's states and progress parameters are read
/// (as iOS 27.2 sends them); what counts as progress; and what a download that makes none
/// says and does (decision 32).
struct FontDownloadStateTests {
    private func state(after events: [FontMatchEvent], from start: FontDownloadState = .notDownloaded) -> FontDownloadState {
        var state = start
        for event in events { state.apply(event) }
        return state
    }

    @Test func aDownloadToTheEnd() {
        #expect(state(after: [.querying, .willBeginDownloading]) == .downloading(0))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 42)]) == .downloading(0.42))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 100), .didFinishDownloading, .didMatch, .didFinish]) == .onDevice)
    }

    /// An asset already on the device matches with no download step.
    @Test func aMatchWithoutADownload() {
        #expect(state(after: [.didMatch, .didFinish]) == .onDevice)
    }

    @Test func progressIsClamped() {
        #expect(state(after: [.downloading(percent: 150)]) == .downloading(1))
        #expect(state(after: [.downloading(percent: -3)]) == .downloading(0))
        #expect(state(after: [.downloading(percent: .nan)]) == .downloading(0))
    }

    /// The ring never goes back: not for a lower number, not for a step with no numbers, not
    /// for the next asset of the family (Heiti SC has two).
    @Test func theRingNeverGoesBack() {
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 60), .downloading(percent: 20)]) == .downloading(0.6))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 60), .downloading(FontDownloadProgress())]) == .downloading(0.6))
        #expect(state(after: [.downloading(percent: 50), .didFinishDownloading, .willBeginDownloading]) == .downloading(0.5))
        #expect(state(after: [.downloading(percent: 60), .stalled, .querying]) == .downloading(0.6))
    }

    @Test func nothingUndoesAMatch() {
        for event: FontMatchEvent in [.willBeginDownloading, .downloading(percent: 10), .didFail(.other), .didFinish, .canceled, .stalled] {
            #expect(state(after: [event], from: .onDevice) == .onDevice)
        }
    }

    @Test func aFailureStaysThroughTheEnd() {
        #expect(state(after: [.willBeginDownloading, .didFail(.connection)]) == .failed(.connection))
        #expect(state(after: [.willBeginDownloading, .didFail(.connection), .didFinish]) == .failed(.connection))
        #expect(state(after: [.didFail(.other), .didFinish]) == .failed(.other))
        // CoreText may report an error and go on (an error "may be called multiple times").
        #expect(state(after: [.didFail(.other), .downloading(percent: 40), .didMatch, .didFinish]) == .onDevice)
    }

    @Test func theEndWithoutAMatchIsNotFound() {
        #expect(state(after: [.didFinish]) == .failed(.notFound))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 60), .didFinish]) == .failed(.notFound))
    }

    @Test func aCancelGoesBackToNotDownloaded() {
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 30), .canceled]) == .notDownloaded)
        #expect(state(after: [.canceled]) == .notDownloaded)
        // The stall policy cancels after a failure was seen: the failure stays.
        #expect(state(after: [.didFail(.connection), .canceled]) == .failed(.connection))
    }

    @Test func aFailedFamilyCanTryAgain() {
        #expect(state(after: [.willBeginDownloading], from: .failed(.connection)) == .downloading(0))
    }

    // MARK: - Progress

    /// The bytes when CoreText knows the total, else the percentage (0 ... 100).
    @Test func theShareDownloaded() {
        #expect(FontDownloadProgress(percent: 42).fraction == 0.42)
        #expect(FontDownloadProgress(percent: 10, downloadedBytes: 25, totalBytes: 100).fraction == 0.25)
        #expect(FontDownloadProgress(percent: 10, downloadedBytes: 25, totalBytes: 0).fraction == 0.1)
        #expect(FontDownloadProgress(downloadedBytes: 25).fraction == nil)
        #expect(FontDownloadProgress().fraction == nil)
        #expect(FontDownloadProgress(downloadedBytes: 150, totalBytes: 100).fraction == 1)
    }

    @Test func progressIsALaterPhaseOrMoreBytes() {
        let first = FontMatchEvent.downloading(FontDownloadProgress(percent: 0, downloadedBytes: 0, totalBytes: 100))
        let steps: [(FontMatchEvent, Bool)] = [
            (.querying, true),
            (.querying, false),
            (.stalled, false),
            (.willBeginDownloading, true),
            (first, true),
            // The same numbers again, a stall, an error, or no numbers: not progress.
            (first, false),
            (.stalled, false),
            (.didFail(.connection), false),
            (.downloading(FontDownloadProgress()), false),
            (.downloading(FontDownloadProgress(percent: 0, downloadedBytes: 1, totalBytes: 100)), true),
            (.downloading(percent: 5), true),
            (.downloading(percent: 4), false),
            (.didFinishDownloading, true),
            // The family's next asset starts its numbers again.
            (.willBeginDownloading, true),
            (.downloading(percent: 1), true),
            (.didFinishDownloading, true),
            (.didMatch, true),
            (.didFinish, true),
            (.canceled, false),
        ]
        var mark = FontMatchMark()
        for (index, (event, isProgress)) in steps.enumerated() {
            let advanced = mark.advances(with: event)
            #expect(advanced == isProgress, "step \(index): \(String(describing: event))")
        }
    }

    // MARK: - A download that makes no progress

    private let policy = FontStallPolicy(waitAfter: .seconds(2), timeout: .seconds(30))

    /// On a network iOS downloads on, no progress is normal (CoreText counts no bytes while an
    /// asset downloads): no line, no timeout.
    @Test func noProgressOnWiFiIsNormal() {
        #expect(policy.verdict(idle: .seconds(1), network: .other) == .downloading)
        #expect(policy.verdict(idle: .seconds(600), network: .other) == .downloading)
    }

    /// Where iOS holds font downloads, the row says so and the download waits until the
    /// network allows it or the user cancels.
    @Test func whereIOSHoldsTheDownloadItSaysSo() {
        #expect(policy.verdict(idle: .seconds(1), network: .cellularOnly) == .downloading)
        #expect(policy.verdict(idle: .seconds(2), network: .cellularOnly) == .waiting(.wifi))
        #expect(policy.verdict(idle: .seconds(600), network: .cellularOnly) == .waiting(.wifi))
        #expect(policy.verdict(idle: .seconds(2), network: .lowDataMode) == .waiting(.lowDataModeOff))
        #expect(policy.verdict(idle: .seconds(600), network: .lowDataMode) == .waiting(.lowDataModeOff))
    }

    @Test func offlineItWaitsThenFails() {
        #expect(policy.verdict(idle: .seconds(1), network: .offline) == .downloading)
        #expect(policy.verdict(idle: .seconds(2), network: .offline) == .waiting(.network))
        #expect(policy.verdict(idle: .seconds(30), network: .offline) == .failed(.connection))
    }

    @Test func aFailureReadsByTheNetwork() {
        #expect(FontStallPolicy.failure(.connection, on: .cellularOnly) == .wifiRequired)
        #expect(FontStallPolicy.failure(.notFound, on: .cellularOnly) == .wifiRequired)
        #expect(FontStallPolicy.failure(.other, on: .lowDataMode) == .lowDataMode)
        #expect(FontStallPolicy.failure(.other, on: .offline) == .connection)
        #expect(FontStallPolicy.failure(.notFound, on: .offline) == .notFound)
        #expect(FontStallPolicy.failure(.other, on: .other) == .other)
    }

    /// The row's size and turning ring follow the asset's download.
    @Test func theRowFollowsTheAsset() {
        var activity = FontDownloadActivity()
        let steps: [FontMatchEvent] = [
            .querying, .willBeginDownloading, .downloading(FontDownloadProgress(downloadedBytes: 0, totalBytes: 58_926_617)), .stalled,
        ]
        for step in steps { activity.apply(step) }
        #expect(activity == FontDownloadActivity(totalBytes: 58_926_617, isTransferring: true))
        activity.apply(.downloading(FontDownloadProgress(percent: 50, downloadedBytes: 29_798_461, totalBytes: 58_926_617)))
        activity.apply(.didFinishDownloading)
        #expect(!activity.isTransferring)
        activity.apply(.willBeginDownloading)
        #expect(activity.isTransferring)
        activity.apply(.didMatch)
        #expect(activity == FontDownloadActivity(totalBytes: 58_926_617))
        // No total yet: none is kept.
        var unknown = FontDownloadActivity()
        unknown.apply(.downloading(FontDownloadProgress(downloadedBytes: 0, totalBytes: 0)))
        #expect(unknown.totalBytes == nil)
    }

    // MARK: - CoreText's states and parameters

    private func events(_ state: CTFontDescriptorMatchingState, _ parameters: [CFString: Any] = [:]) -> [FontMatchEvent] {
        let dictionary = NSMutableDictionary()
        for (key, value) in parameters { dictionary[key as String] = value }
        return CoreTextFontMatcher.events(for: state, parameters: dictionary)
    }

    @Test func coreTextStates() {
        #expect(events(.didBegin).isEmpty)
        #expect(events(.willBeginQuerying) == [.querying])
        #expect(events(.stalled) == [.stalled])
        #expect(events(.didMatch) == [.didMatch])
        #expect(events(.didFinish) == [.didFinish])
        #expect(events(.didFailWithError) == [.didFail(.other)])
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        #expect(events(.didFailWithError, [kCTFontDescriptorMatchingError: offline]) == [.didFail(.connection)])
    }

    /// The numbers come with willBeginDownloading and didFinishDownloading (iOS 27.2 sends no
    /// `downloading` while an asset downloads, only `stalled`); the percentage is 0 ... 100.
    @Test func coreTextProgress() {
        let total = NSNumber(value: 58_926_617)
        let begin = events(
            .willBeginDownloading,
            [
                kCTFontDescriptorMatchingTotalDownloadedSize: NSNumber(value: 0),
                kCTFontDescriptorMatchingTotalAssetSize: total,
                kCTFontDescriptorMatchingCurrentAssetSize: NSNumber(value: 29_798_461),
            ])
        #expect(begin == [.willBeginDownloading, .downloading(FontDownloadProgress(downloadedBytes: 0, totalBytes: 58_926_617))])
        let firstAsset = events(
            .didFinishDownloading,
            [
                kCTFontDescriptorMatchingPercentage: NSNumber(value: 50),
                kCTFontDescriptorMatchingTotalDownloadedSize: NSNumber(value: 29_798_461),
                kCTFontDescriptorMatchingTotalAssetSize: total,
            ])
        let progress = FontDownloadProgress(percent: 50, downloadedBytes: 29_798_461, totalBytes: 58_926_617)
        #expect(firstAsset == [.downloading(progress), .didFinishDownloading])
        #expect(progress.fraction.map { ($0 * 100).rounded() } == 51)
        #expect(events(.downloading, [kCTFontDescriptorMatchingPercentage: NSNumber(value: 12.5)]) == [.downloading(percent: 12.5)])
        #expect(events(.downloading) == [.downloading(FontDownloadProgress())])
    }

    // MARK: - CoreText's errors

    @Test func networkErrorsAreConnectionFailures() {
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        #expect(CoreTextFontMatcher.failure(for: offline) == .connection)
        let down = NSError(domain: NSPOSIXErrorDomain, code: Int(ENETDOWN))
        #expect(CoreTextFontMatcher.failure(for: down) == .connection)
        let wrapped = NSError(domain: "com.apple.MobileAssetError.Download", code: 3, userInfo: [NSUnderlyingErrorKey: offline])
        #expect(CoreTextFontMatcher.failure(for: wrapped) == .connection)
    }

    @Test func otherErrorsAreTheFontServices() {
        #expect(CoreTextFontMatcher.failure(for: NSError(domain: "com.apple.CoreText.CTFontManagerErrorDomain", code: 305)) == .other)
        #expect(CoreTextFontMatcher.failure(for: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))) == .other)
        #expect(CoreTextFontMatcher.failure(for: nil) == .other)
    }
}
