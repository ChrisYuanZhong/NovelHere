#if os(iOS)
import AzureTTS
import Foundation
import Listening
import ListeningCoordinator
import Playback

/// Everything the app hands `NovelHereServices.launch`, on the system's real parts (PLAN 6.12):
/// Application Support, the Keychain, the path monitor, the audio engine, the on-device
/// voices, the audio session, Now Playing, remote commands, background tasks and Azure, and
/// for downloads the continued-processing task, the free space, the background
/// availability and the local notifications (design-3 §5.3).
///
/// Made once, at app start and not in a view (PLAN 7: the command handlers and the audio
/// session controller exist on a background launch with no window). `make()` can be called
/// again for a launch that is retried; the adapters and the observers stay the ones made
/// here, so no command handler is registered twice.
@MainActor
public final class SystemEnvironment {
    /// The system's events for `NovelHereServices.handle(_:)`: audio-session interruptions
    /// and resumptions, route changes, media-services resets, protected data, and remote
    /// commands, in the order they came. Buffered until read, so a command that arrives
    /// while the services launch is handled once they are up.
    public let events: AsyncStream<SystemEvent>

    private let secrets = KeychainSecretStore()
    private let session = SystemAudioSession()
    private let nowPlaying: SystemNowPlaying
    private let remoteCommands: SystemRemoteCommands
    private let backgroundTasks = SystemBackgroundTasks()
    private let notifications: NotificationEvents
    // Downloads (design-3 §5.3): one of each per process, like the adapters above, so a
    // retried launch registers no background-task identifier twice.
    private let continuedProcessing = SystemContinuedProcessing()
    private let backgroundAvailability = SystemBackgroundAvailability()
    private let notifier = SystemDownloadNotifications()

    /// - Parameter drawCover: Now Playing's artwork for a book without a cover file (the
    ///   app's generated cover, decision 117).
    public init(center: NotificationCenter = .default, drawCover: SystemNowPlaying.CoverDrawing? = nil) {
        let (events, continuation) = AsyncStream.makeStream(of: SystemEvent.self, bufferingPolicy: .unbounded)
        self.events = events
        nowPlaying = SystemNowPlaying(drawCover: drawCover)
        let sink: @Sendable (SystemEvent) -> Void = { continuation.yield($0) }
        remoteCommands = SystemRemoteCommands(sink: sink)
        notifications = NotificationEvents(center: center, mappings: SystemSessionEvents.mappings, sink: sink)
    }

    /// The environment, with the Application Support directory made if it is missing.
    /// `cloud` is left nil, so the facade builds the provider and check itself:
    /// `AzureSpeechClient` on this Keychain and on the environment's clock (the gate's).
    /// Nothing is sent to it before the user's consent (`NovelHereServices.giveCloudConsent`).
    public func make() throws(LaunchError) -> NovelHereServices.Environment {
        let applicationSupport: URL
        do {
            applicationSupport = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        } catch {
            throw .fileSystem(code: (error as NSError).code)
        }
        return NovelHereServices.Environment(
            applicationSupport: applicationSupport, secrets: secrets, pathMonitor: SystemNetworkPathMonitor(),
            makeRenderer: { EngineAudioRenderer(diagnostics: $0) }, localVoices: SystemVoiceProvider(), session: session,
            nowPlaying: nowPlaying, remoteCommands: remoteCommands, backgroundTasks: backgroundTasks,
            treatsNoPathAsDegraded: Self.isSimulator, continuedProcessing: continuedProcessing,
            freeSpace: SystemFreeSpace(directory: applicationSupport), backgroundAvailability: backgroundAvailability,
            notifier: notifier)
    }

    /// PLAN 6.7 rule 1: the simulator's path monitor can stick on "no path".
    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
            true
        #else
            false
        #endif
    }
}
#endif
