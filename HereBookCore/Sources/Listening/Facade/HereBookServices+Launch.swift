import AudioStore
import AzureTTS
import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ReaderFonts
import Storage
import TTSControl
import TTSPlanning

// Launch (the order is on the type) and the observations of its step 6.
extension HereBookServices {
    /// The books whose resume position retention keeps audio for (PLAN 6.3 "each recent
    /// book"). The plan gives no number.
    static let resumeReserveBooks = 10

    /// Builds and starts everything (see the type's description for the order).
    public static func launch(_ environment: Environment) async throws(LaunchError) -> HereBookServices {
        let layout = ApplicationSupportLayout(environment.applicationSupport)
        let database: StorageDatabase
        do {
            database = try StorageDatabase(fileURL: layout.database, dateSource: environment.dates)
        } catch {
            throw .database(error)
        }
        do {
            try FileManager.default.createDirectory(at: layout.books, withIntermediateDirectories: true)
        } catch {
            throw .fileSystem(code: (error as NSError).code)
        }
        let audioStore = AudioStore(
            root: layout.audio, index: database.audioPieces, diagnostics: database.diagnostics, dates: environment.dates)
        let leftovers: [Leftover]
        do throws(AudioStoreError) {
            leftovers = try await audioStore.reconcile().leftovers
        } catch {
            throw .audioStore(error)
        }
        var configs: [StoredCloudConfig]
        let settings: ListeningSettingsValues
        let rules: [ReplacementRule]
        let recent: [SavedPosition]
        let consent: Date?
        do throws(StorageError) {
            configs = try await database.cloudConfigs.all()
            settings = try await ListeningSettingsValues.load(from: database.settings)
            rules = try await database.replacementRules.all()
            recent = try await database.positions.recent(.listening, limit: resumeReserveBooks)
            consent = try await database.settings.value(for: PrivacySettings.cloudConsent)
        } catch {
            throw .database(error)
        }
        removeOrphanedSecrets(keeping: configs, secrets: environment.secrets)
        configs = await matchingStoredKeys(configs, secrets: environment.secrets, repository: database.cloudConfigs)
        let resumePositions = Self.resumePositions(recent)
        _ = try? await audioStore.applyRetention(
            BufferPolicy(settings: settings.buffer, speed: settings.playbackRate), resumePositions: resumePositions,
            playingBookID: recent.first?.bookID)

        let library = BookLibrary(
            root: layout.books, catalog: database.books, rules: StoredRuleSource(rules: database.replacementRules),
            audio: StoreAudioRemover(store: audioStore), dates: environment.dates)
        await library.removeOrphanedDirectories()

        let scheduler = makeScheduler(environment, database: database, audioStore: audioStore, library: library)
        await scheduler.setConfigs(schedulerConfigs(configs, hasCloudConsent: consent != nil, speed: settings.playbackRate))
        await scheduler.setSettings(settings.scheduler)
        await scheduler.setResumePositions(resumePositions)
        await scheduler.start()
        let salvage = Task.detached { await scheduler.salvageLeftovers(leftovers) }

        let coordinator = PlaybackCoordinator(
            PlaybackCoordinator.Dependencies(
                scheduler: scheduler, bookText: library, pieces: StoredPieceAudio(store: audioStore),
                renderer: environment.makeRenderer(), localVoices: environment.localVoices,
                positions: StoragePositionStore(positions: database.positions), session: environment.session,
                nowPlaying: CoverFillingNowPlaying(inner: environment.nowPlaying, library: library),
                remoteCommands: environment.remoteCommands, backgroundTasks: environment.backgroundTasks,
                diagnostics: database.diagnostics, clock: environment.clock),
            preferences: settings.preferences)
        await coordinator.start()
        if let last = recent.first {
            // A book whose text cannot be served stays closed; the library still lists it.
            try? await coordinator.open(bookID: last.bookID, at: .resume)
        }

        // Fonts are the reader's, not playback's: registered after the launch returns.
        let fonts = FontLibrary(root: layout.fonts)
        let fontRegistration = Task.detached { await fonts.registerAll() }

        let services = HereBookServices(
            environment: environment, database: database, audioStore: audioStore, library: library,
            scheduler: scheduler, coordinator: coordinator, salvage: salvage, fonts: fonts,
            fontRegistration: fontRegistration, themeImages: ThemeImageStore(root: layout.themes), storedConfigs: configs,
            settings: settings, rules: rules, hasCloudConsent: consent != nil)
        services.observeStores()
        return services
    }

    private static func makeScheduler(
        _ environment: Environment, database: StorageDatabase, audioStore: AudioStore, library: BookLibrary
    ) -> SynthesisScheduler {
        let cloud = environment.cloud ?? AzureSpeechClient(secrets: environment.secrets, clock: environment.clock)
        var gatePolicy = CloudGate<String>.Policy()
        gatePolicy.treatNoPathAsDegraded = environment.treatsNoPathAsDegraded
        return SynthesisScheduler(SynthesisScheduler.Dependencies(
            provider: cloud, probe: cloud, pathMonitor: environment.pathMonitor, audioStore: audioStore,
            bookText: library, usageStore: database.usage, linkMemory: database.linkMemory,
            configSuccess: StoredConfigSuccess(configs: database.cloudConfigs), diagnostics: database.diagnostics,
            clock: environment.clock, dates: environment.dates, gatePolicy: gatePolicy))
    }

    static func resumePositions(_ recent: [SavedPosition]) -> [String: TextPosition] {
        Dictionary(recent.map { ($0.bookID, $0.position) }, uniquingKeysWith: { newest, _ in newest })
    }

    // MARK: - Step 6

    /// Follows the tables whose changes steer the listening layer: settings and configs
    /// (pushed, see `push`), replacement rules (the library prepares TTS text again) and
    /// recent listening positions (retention's resume reserve); and the coordinator's speed,
    /// which a remote command can change (`keepRate`). Each table through `storage`, so a
    /// read failure does not end the following.
    ///
    /// The cloud consent is not followed: only `giveCloudConsent` and `withdrawCloudConsent`
    /// write it, and they push the configs themselves. Following it as well let a value read
    /// before one of them (the launch's nil, arriving late) take the configs away again
    /// after `giveCloudConsent` had returned.
    private func observeStores() {
        let settings = settings()
        let repositories = (configs: database.cloudConfigs, rules: database.replacementRules, positions: database.positions)
        let recentBooks = Self.resumeReserveBooks
        let configs = storage.lasting { repositories.configs.observe() }
        let rules = storage.lasting { repositories.rules.observe() }
        let positions = storage.lasting { repositories.positions.observeRecent(.listening, limit: recentBooks) }
        let snapshots = coordinator.snapshots()
        observers = [
            Task { [weak self] in
                for await values in settings { await self?.push(values) }
            },
            Task { [weak self] in
                for await list in configs { await self?.push(list) }
            },
            Task { [weak self] in
                for await list in rules { await self?.push(list) }
            },
            Task { [weak self] in
                for await recent in positions {
                    await self?.scheduler.setResumePositions(Self.resumePositions(recent))
                }
            },
            Task { [weak self] in
                for await _ in snapshots { await self?.keepRate() }
            },
        ]
    }
}

/// Where everything lives under Application Support (PLAN 11).
struct ApplicationSupportLayout {
    let database: URL
    /// Piece files, excluded from backups (`AudioStore`).
    let audio: URL
    /// One directory per book (`BookLibrary`), backed up.
    let books: URL
    /// Imported font files (`FontLibrary`), backed up.
    let fonts: URL
    /// The reader's theme pictures (`ThemeImageStore`), backed up.
    let themes: URL

    init(_ applicationSupport: URL) {
        database = applicationSupport.appendingPathComponent("HereBook.sqlite")
        audio = applicationSupport.appendingPathComponent("Audio", isDirectory: true)
        books = applicationSupport.appendingPathComponent("Books", isDirectory: true)
        fonts = applicationSupport.appendingPathComponent("Fonts", isDirectory: true)
        themes = applicationSupport.appendingPathComponent("Themes", isDirectory: true)
    }
}
