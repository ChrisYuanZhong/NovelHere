import Foundation
import Testing
@testable import HereBook

/// A family's state through the steps of a match (design-2 §5.4: `FontDownloadState.apply`),
/// including cancel and failure, and how CoreText's errors are read.
struct FontDownloadStateTests {
    private func state(after events: [FontMatchEvent], from start: FontDownloadState = .notDownloaded) -> FontDownloadState {
        var state = start
        for event in events { state.apply(event) }
        return state
    }

    @Test func aDownloadToTheEnd() {
        #expect(state(after: [.willBeginDownloading]) == .downloading(0))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 42)]) == .downloading(0.42))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 100), .didMatch, .didFinish]) == .onDevice)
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

    @Test func nothingUndoesAMatch() {
        for event: FontMatchEvent in [.willBeginDownloading, .downloading(percent: 10), .didFail(.other), .didFinish, .canceled] {
            #expect(state(after: [event], from: .onDevice) == .onDevice)
        }
    }

    @Test func aFailureStaysThroughTheEnd() {
        #expect(state(after: [.willBeginDownloading, .didFail(.connection)]) == .failed(.connection))
        #expect(state(after: [.willBeginDownloading, .didFail(.connection), .didFinish]) == .failed(.connection))
        #expect(state(after: [.didFail(.other), .didFinish]) == .failed(.other))
    }

    @Test func theEndWithoutAMatchIsNotFound() {
        #expect(state(after: [.didFinish]) == .failed(.notFound))
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 60), .didFinish]) == .failed(.notFound))
    }

    @Test func aCancelGoesBackToNotDownloaded() {
        #expect(state(after: [.willBeginDownloading, .downloading(percent: 30), .canceled]) == .notDownloaded)
        #expect(state(after: [.canceled]) == .notDownloaded)
        // The no-progress timeout cancels after a failure was seen: the failure stays.
        #expect(state(after: [.didFail(.connection), .canceled]) == .failed(.connection))
    }

    @Test func aFailedFamilyCanTryAgain() {
        #expect(state(after: [.willBeginDownloading], from: .failed(.connection)) == .downloading(0))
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
