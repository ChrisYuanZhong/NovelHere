import CoreModel
import Foundation
import Listening
import ListeningContracts
import Observation
import OSLog
import TTSConfig
import TTSControl

/// Play Sample of the Azure setup and the voice editor (design-2 §7.5, §8): one request
/// only when tapped; a sample made of the same voice settings, text and speed is replayed
/// for free; the book pauses first, so two voices never speak at once; tapping again, or
/// leaving the page, stops it.
@Observable
@MainActor
final class SampleSession {
    enum State: Equatable {
        case idle
        case loading
        case failed(CloudCallFailure)
    }

    private(set) var state = State.idle
    let player = SamplePlayer()
    /// The samples made here, by what they were made of (`key`).
    @ObservationIgnored private var kept: [String: SampleAudio] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    /// How a failure is worded: Azure's, or an OpenAI-compatible server's (decision 96).
    @ObservationIgnored private let wording: @MainActor (CloudCallFailure) -> String?
    #if DEBUG
        /// Where a played sample is logged (counted characters, sent or kept); nil: nowhere.
        @ObservationIgnored private let logger: Logger?
    #endif

    #if DEBUG
        init(logger: Logger? = nil, wording: @escaping @MainActor (CloudCallFailure) -> String? = AzureSetupText.message) {
            self.logger = logger
            self.wording = wording
        }
    #else
        init(wording: @escaping @MainActor (CloudCallFailure) -> String? = AzureSetupText.message) {
            self.wording = wording
        }
    #endif

    var isLoading: Bool { state == .loading }

    /// A sample is on its way or being heard: the button stops it.
    var isActive: Bool { player.isPlaying || isLoading }

    /// The last sample's failure, worded.
    var failure: String? {
        guard case .failed(let failure) = state else { return nil }
        return wording(failure)
    }

    /// A sample of `request` was made here: Play Sample replays it for free.
    func hasSample(of request: SampleRequest) -> Bool {
        kept[Self.key(request)] != nil
    }

    /// Makes a sample of `request` without playing it, kept for Play Sample: the OpenAI-
    /// compatible setup's check that the server speaks with the voice (decision 96).
    func prepare(_ request: SampleRequest, model: AppModel) async throws(CloudCallFailure) {
        let key = Self.key(request)
        guard kept[key] == nil else { return }
        kept[key] = try await model.services.playSample(request)
    }

    /// Plays a sample of `request` (sent, or replayed when one of the same was made here);
    /// `needsConsent` when the call needed the cloud consent.
    func play(_ request: SampleRequest, model: AppModel, needsConsent: @escaping () -> Void) {
        state = .loading
        task?.cancel()
        let key = Self.key(request)
        let kept = kept[key]
        task = Task {
            do throws(CloudCallFailure) {
                let audio: SampleAudio
                if let kept {
                    audio = kept
                } else {
                    audio = try await model.services.playSample(request)
                }
                guard !Task.isCancelled else { return }
                self.kept[key] = audio
                state = .idle
                #if DEBUG
                    logger?.info("Play Sample: \(audio.countedCharacters, privacy: .public) counted characters, \(kept == nil ? "sent" : "kept", privacy: .public), voice \(request.config.voice, privacy: .public), pitch \(request.config.azure?.pitch ?? "none", privacy: .public)")
                #endif
                try? await player.play(audio) { await model.pauseIfAudible() }
            } catch .needsConsent {
                state = .idle
                needsConsent()
            } catch .canceled {
                state = .idle
            } catch {
                state = Task.isCancelled ? .idle : .failed(error)
            }
        }
    }

    /// Forgets the samples made here, so the next is sent: the key changed, and a sample
    /// proves only that the key it was made with works.
    func forgetSamples() {
        kept = [:]
    }

    func stop() {
        task?.cancel()
        task = nil
        player.stop()
        if state == .loading { state = .idle }
    }

    /// What makes a sample: the voice settings, the text and the speed it is sent at.
    static func key(_ request: SampleRequest) -> String {
        request.config.fingerprint.stableString + "|" + request.text + "|" + String(PlaybackRate.normalized(request.speed))
    }
}
