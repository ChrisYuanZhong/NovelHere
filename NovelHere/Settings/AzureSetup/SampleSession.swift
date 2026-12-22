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
/// leaving the page, stops it, and so does the book when it starts
/// (`stopsSampleWhenBookPlays`).
@Observable
@MainActor
final class SampleSession {
    enum State: Equatable {
        case idle
        case loading
        case failed(CloudCallFailure)
        /// The audio came (and is kept) but couldn't be played: the audio session was
        /// refused (a phone call) or the engine didn't start.
        case couldNotPlay
    }

    private(set) var state = State.idle
    let player = SamplePlayer()
    /// The samples made here, by what they were made of (`key`).
    @ObservationIgnored private var kept: [String: SampleAudio] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Tells the current tap's task from an older one, which no longer sets `state`.
    @ObservationIgnored private var playCount = 0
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
        switch state {
        case .failed(let failure):
            wording(failure)
        case .couldNotPlay:
            Self.couldNotPlayText
        case .idle, .loading:
            nil
        }
    }

    /// Also said of an on-device voice's preview (`OnDeviceVoicesView`).
    static var couldNotPlayText: String {
        String(localized: "The sample couldn't be played.", comment: "Voice setup and editor: Play Sample's audio came but couldn't be played (the audio session was refused, as during a call).")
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
    /// It stays `.loading` until the sample is heard (the book's pause and the audio session
    /// come first), so a tap meanwhile stops it rather than starting a second one.
    func play(_ request: SampleRequest, model: AppModel, needsConsent: @escaping () -> Void) {
        task?.cancel()
        playCount += 1
        let current = playCount
        state = .loading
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
                #if DEBUG
                    logger?.info("Play Sample: \(audio.countedCharacters, privacy: .public) counted characters, \(kept == nil ? "sent" : "kept", privacy: .public), voice \(request.config.voice, privacy: .public), pitch \(request.config.azure?.pitch ?? "none", privacy: .public)")
                #endif
                do {
                    try await player.play(audio, hold: SampleAudioHold(model.services)) { await model.pauseIfAudible() }
                    end(current, .idle)
                } catch {
                    end(current, Task.isCancelled ? .idle : .couldNotPlay)
                }
            } catch .needsConsent {
                guard current == playCount else { return }
                state = .idle
                needsConsent()
            } catch .canceled {
                end(current, .idle)
            } catch {
                end(current, Task.isCancelled ? .idle : .failed(error))
            }
        }
    }

    /// Sets `state` for the play `current`, unless a later tap or `stop()` replaced it.
    private func end(_ current: Int, _ new: State) {
        guard current == playCount else { return }
        state = new
    }

    /// Forgets the samples made here, so the next is sent: the key changed, and a sample
    /// proves only that the key it was made with works.
    func forgetSamples() {
        kept = [:]
    }

    func stop() {
        task?.cancel()
        task = nil
        playCount += 1
        player.stop()
        if state == .loading { state = .idle }
    }

    /// What makes a sample: the voice settings, the text and the speed it is sent at.
    static func key(_ request: SampleRequest) -> String {
        request.config.fingerprint.stableString + "|" + request.text + "|" + String(PlaybackRate.normalized(request.speed))
    }
}
