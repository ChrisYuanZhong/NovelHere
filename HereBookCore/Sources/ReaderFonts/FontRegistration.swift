import CoreText
import Foundation
import Synchronization

/// How `FontLibrary` makes font files available to the process: CoreText's font manager
/// (`FontRegistration`), or what a test puts in its place.
struct FontRegistrar: Sendable {
    /// Registers the files; returns those refused.
    var register: @Sendable ([URL]) async -> Set<URL>
    /// Takes the files' fonts back; returns those that could not be.
    var unregister: @Sendable ([URL]) async -> Set<URL>

    static let coreText = FontRegistrar(register: FontRegistration.register, unregister: FontRegistration.unregister)
}

/// CoreText's font manager for this process only (`CTFontManagerScope.process`): a font
/// registered here is found by name (`UIFont(name:size:)`, CoreText matching) until the
/// process ends or it is unregistered, and no other app sees it.
enum FontRegistration {
    /// CoreText's "already registered" (`kCTFontManagerErrorAlreadyRegistered`): the font
    /// is available, which is what was asked.
    static let alreadyRegistered = 105
    /// "Not registered" (`kCTFontManagerErrorNotRegistered`): nothing to take back.
    static let notRegistered = 201

    /// Registers the files; returns those CoreText refused.
    static func register(_ urls: [URL]) async -> Set<URL> {
        guard !urls.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            let failures = Failures(continuation, urls: urls, ignoring: alreadyRegistered)
            CTFontManagerRegisterFontURLs(urls as CFArray, .process, true) { errors, done in
                failures.note(errors, done: done)
            }
        }
    }

    /// Takes the files' fonts back; returns those CoreText could not unregister.
    static func unregister(_ urls: [URL]) async -> Set<URL> {
        guard !urls.isEmpty else { return [] }
        return await withCheckedContinuation { continuation in
            let failures = Failures(continuation, urls: urls, ignoring: notRegistered)
            CTFontManagerUnregisterFontURLs(urls as CFArray, .process) { errors, done in
                failures.note(errors, done: done)
            }
        }
    }

    /// Collects the URLs of the errors CoreText reports (the handler may be called several
    /// times) and resumes once, when it says it is done. An error that names no file counts
    /// for every file asked about.
    private final class Failures: Sendable {
        private let state: Mutex<(urls: Set<URL>, continuation: CheckedContinuation<Set<URL>, Never>?)>
        private let asked: [URL]
        private let ignoredCode: Int

        init(_ continuation: CheckedContinuation<Set<URL>, Never>, urls: [URL], ignoring code: Int) {
            state = Mutex(([], continuation))
            asked = urls
            ignoredCode = code
        }

        func note(_ errors: CFArray, done: Bool) -> Bool {
            let reported = (errors as? [CFError] ?? []).filter { CFErrorGetCode($0) != ignoredCode }
            let urls = reported.flatMap { error -> [URL] in
                let info = CFErrorCopyUserInfo(error) as? [String: Any]
                let named = info?[kCTFontManagerErrorFontURLsKey as String] as? [URL] ?? []
                return named.isEmpty ? asked : named
            }
            let finished = state.withLock { state -> (Set<URL>, CheckedContinuation<Set<URL>, Never>)? in
                state.urls.formUnion(urls)
                guard done, let continuation = state.continuation else { return nil }
                state.continuation = nil
                return (state.urls, continuation)
            }
            if let (urls, continuation) = finished { continuation.resume(returning: urls) }
            return true
        }
    }
}
