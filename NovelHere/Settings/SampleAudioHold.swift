import Listening
import ListeningCoordinator
import SwiftUI

/// The audio session as a sample or a voice's preview uses it: activated before it plays and
/// given back when it ends, so that the music it stopped may go on. With another one begun
/// meanwhile the session is that one's, and nothing is given back.
@MainActor
final class SampleAudioHold {
    /// The one begun last, until the session is given back.
    private static var latest: SampleAudioHold?
    /// The last giving back: the next activation waits for it, so it can't undo that one.
    private(set) static var releasing: Task<Void, Never>?

    private let start: () async throws -> Void
    private let release: () async -> Void
    private var isActivating = false
    private var isEnded = false

    init(start: @escaping () async throws -> Void = {}, release: @escaping () async -> Void) {
        self.start = start
        self.release = release
        Self.latest = self
    }

    convenience init(_ services: NovelHereServices) {
        self.init(
            start: { try await services.activateAudioSessionForSample() },
            release: { await services.releaseAudioSessionAfterSample() })
    }

    func activate() async throws {
        await Self.releasing?.value
        guard !isEnded else { return }
        isActivating = true
        defer {
            isActivating = false
            if isEnded { giveBack() }
        }
        try await start()
    }

    /// The sample ended, was stopped or never played. During an activation the session is
    /// given back after it.
    func end() {
        guard !isEnded else { return }
        isEnded = true
        if !isActivating { giveBack() }
    }

    private func giveBack() {
        guard Self.latest === self else { return }
        Self.releasing = Task {
            guard Self.latest === self else { return }
            Self.latest = nil
            await release()
        }
    }
}

extension View {
    /// Stops the page's sample or preview, one still loading too, when the book starts to be
    /// heard (the mini player, the Lock Screen, headphones), so two voices never speak at
    /// once. A book that is heard already is no start: the sample pauses it (`pauseIfAudible`).
    func stopsSampleWhenBookPlays(_ stop: @escaping () -> Void) -> some View {
        modifier(SampleStopsWhenBookPlays(stop: stop))
    }
}

private struct SampleStopsWhenBookPlays: ViewModifier {
    let stop: () -> Void
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        // The stream, not `onChange`: a play on the Lock Screen comes while the page isn't drawn.
        content.task {
            var wasAudible = AppModel.isAudible(model.services.coordinator.snapshot.state)
            for await snapshot in model.services.nowPlaying() {
                let isAudible = AppModel.isAudible(snapshot.state)
                if isAudible && !wasAudible { stop() }
                wasAudible = isAudible
            }
        }
    }
}
