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
import TTSConfig
import TTSControl
import TTSPlanning

// Launch (the order is on the type) and the observations of its step 6.
extension NovelHereServices {
    /// The books whose resume position retention keeps audio for (PLAN 6.3 "each recent
    /// book"). The plan gives no number.
    static let resumeReserveBooks = 10

    /// Builds and starts everything (see the type's description for the order).
    public static func launch(_ given: Environment) async throws(LaunchError) -> NovelHereServices {
        var environment = given
        #if DEBUG
            debugEnvironmentAdjustment?(&environment)
        #endif
        let layout = ApplicationSupportLayout(environment.applicationSupport)
        let database = try await openDatabase(layout, dates: environment.dates)
        let audioStore = AudioStore(
            root: layout.audio, index: database.audioPieces, diagnostics: database.diagnostics, dates: environment.dates)
        let reconciliation: Reconciliation
        do throws(AudioStoreError) {
            reconciliation = try await audioStore.reconcile()
        } catch {
            throw .audioStore(error)
        }
        var configs: [StoredCloudConfig]
        let settings: ListeningSettingsValues
        let rules: [ReplacementRule]
        let recent: [SavedPosition]
        let activeBookID: String?
        let consent: Date?
        do throws(StorageError) {
            configs = try await database.cloudConfigs.all()
            settings = try await ListeningSettingsValues.load(from: database.settings)
            rules = try await database.replacementRules.all()
            recent = try await database.positions.recent(.listening, limit: resumeReserveBooks)
            activeBookID = try await activeListening(database.positions)
            consent = try await database.settings.value(for: PrivacySettings.cloudConsent)
        } catch {
            throw .database(error)
        }
        await removeOrphanedSecrets(keeping: configs, secrets: environment.secrets)
        configs = await matchingStoredKeys(configs, secrets: environment.secrets, repository: database.cloudConfigs)
        let resumePositions = Self.resumePositions(recent)
        // Downloads (design-3 §5.5): "active" means running in this process, so every active
        // download is now paused(appClosed), before the scheduler hears of any; it continues
        // when the scene first becomes active. Their holds are read before retention, which
        // is skipped when they can't be read, so held audio is never evicted by mistake.
        _ = try? await database.downloads.pauseActive(reason: .appClosed)
        let downloads = try? await database.downloads.all()
        if let downloads {
            _ = try? await audioStore.applyRetention(
                launchRetentionPolicy(settings, configs: configs), resumePositions: resumePositions, playingBookID: activeBookID,
                currentFingerprints: currentFingerprints(configs),
                holds: downloads.map(\.hold), reconciled: reconciliation.stored)
        }

        let slots = environment.chapterSlots
            ?? (BookLibrary.defaultConcurrentReplacements, BookLibrary.defaultConcurrentPreparations)
        let library = BookLibrary(
            root: layout.books, catalog: database.books, rules: StoredRuleSource(rules: database.replacementRules),
            audio: StoreAudioRemover(store: audioStore), dates: environment.dates,
            concurrentReplacements: slots.replacements, concurrentPreparations: slots.preparations)
        await library.removeOrphanedDirectories()

        let scheduler = makeScheduler(environment, database: database, audioStore: audioStore, library: library)
        await scheduler.setDownloadSources((downloads ?? []).map { DownloadRunner.source($0) })
        await scheduler.setConfigs(schedulerConfigs(configs, hasCloudConsent: consent != nil))
        await scheduler.setSettings(settings.scheduler)
        await scheduler.setResumePositions(resumePositions)
        await scheduler.start()
        let leftovers = reconciliation.leftovers
        let leftoverEnding = Task.detached { await scheduler.discardLeftovers(leftovers) }

        let coordinator = PlaybackCoordinator(
            PlaybackCoordinator.Dependencies(
                scheduler: scheduler, bookText: library, pieces: StoredPieceAudio(store: audioStore),
                renderer: environment.makeRenderer(database.diagnostics), localVoices: environment.localVoices,
                positions: StoragePositionStore(positions: database.positions, books: database.books),
                session: environment.session,
                nowPlaying: CoverFillingNowPlaying(inner: environment.nowPlaying, library: library),
                remoteCommands: environment.remoteCommands, backgroundTasks: environment.backgroundTasks,
                diagnostics: database.diagnostics, clock: environment.clock),
            preferences: settings.preferences(configs: configs))
        await coordinator.start()
        // The active listening progress reopens, paused (decision 91); with none, no book is
        // open until one is read or played. A book whose text cannot be served stays closed
        // and active (the library still lists it): the Continue actions report it.
        if let activeBookID {
            await coordinator.restoreActiveProgress(bookID: activeBookID)
            try? await coordinator.open(bookID: activeBookID, at: .resume)
        }

        // Fonts are the reader's, not playback's: registered after the launch returns.
        let fonts = FontLibrary(root: layout.fonts)
        let fontRegistration = Task.detached { await fonts.registerAll() }

        let services = NovelHereServices(
            environment: environment, database: database, audioStore: audioStore, library: library,
            scheduler: scheduler, coordinator: coordinator, leftoverEnding: leftoverEnding, fonts: fonts,
            fontRegistration: fontRegistration, themeImages: ThemeImageStore(root: layout.themes), storedConfigs: configs,
            settings: settings, rules: rules, hasCloudConsent: consent != nil, downloads: downloads)
        services.observeStores()
        let rowChanges = services.storage.lasting { [downloads = database.downloads] in downloads.observe() }
        await services.downloadRunner.start(keepAlive: coordinator.keepAliveChanges(), rowChanges: rowChanges)
        return services
    }

    /// Opens the database and makes the directory of the books. Off the main actor: opening
    /// can wait for another connection's lock (`StorageDatabase`), and an update of the app
    /// may have migrations to run.
    @concurrent
    private nonisolated static func openDatabase(
        _ layout: ApplicationSupportLayout, dates: any DateSource
    ) async throws(LaunchError) -> StorageDatabase {
        let database: StorageDatabase
        do {
            database = try StorageDatabase(fileURL: layout.database, dateSource: dates)
        } catch {
            throw .database(error)
        }
        do {
            try FileManager.default.createDirectory(at: layout.books, withIntermediateDirectories: true)
        } catch {
            throw .fileSystem(code: (error as NSError).code)
        }
        return database
    }

    #if DEBUG
        /// Debug builds: a change the app makes to the environment every launch is given, set
        /// before the launch (the DEBUG fakes of `-NHFakeContinuedTask` and `-NHFakePath`,
        /// plan 7.3).
        public static var debugEnvironmentAdjustment: ((inout Environment) -> Void)?
    #endif

    private static func makeScheduler(
        _ environment: Environment, database: StorageDatabase, audioStore: AudioStore, library: BookLibrary
    ) -> SynthesisScheduler {
        let cloud = environment.cloud ?? AzureSpeechClient(secrets: environment.secrets, clock: environment.clock)
        var gatePolicy = CloudGate<String>.Policy()
        gatePolicy.treatNoPathAsDegraded = environment.treatsNoPathAsDegraded
        return SynthesisScheduler(SynthesisScheduler.Dependencies(
            provider: cloud, probe: cloud, pathMonitor: environment.pathMonitor, audioStore: audioStore,
            bookText: library, usageStore: database.usage, linkMemory: database.linkMemory,
            configSuccess: StoredConfigSuccess(configs: database.cloudConfigs, diagnostics: database.diagnostics),
            diagnostics: database.diagnostics,
            clock: environment.clock, dates: environment.dates, gatePolicy: gatePolicy,
            downloadStopFlag: environment.stopFlag,
            freeSpace: { [freeSpace = environment.freeSpace] in freeSpace.availableForImportantUsage() }))
    }

    static func resumePositions(_ recent: [SavedPosition]) -> [String: TextPosition] {
        Dictionary(recent.map { ($0.bookID, $0.position) }, uniquingKeysWith: { newest, _ in newest })
    }

    /// The launch's retention policy (design-2 §1.7): stored audio is already at the speed,
    /// so the policy has the pace at the speed: the speed of the first enabled config with a
    /// key (requests-6 decision 49), else 1×. Nothing is measured before the scheduler runs,
    /// so the pace is the seed's ÷ the speed.
    static func launchRetentionPolicy(_ settings: ListeningSettingsValues, configs: [StoredCloudConfig]) -> BufferPolicy {
        let speed = PlaybackRate.normalized(firstUsableSpeed(configs))
        return BufferPolicy(
            settings: settings.buffer, synthesisSpeed: speed,
            secondsPerCharacter: BufferPolicy.defaultSecondsPerCharacter / speed)
    }

    /// The active listening progress's book as stored (decision 91), when that book still has
    /// a listening position; a name left without one (a Stop's two writes cut short by the
    /// process's end) is forgotten. Only the reads can fail the launch: clearing the stale
    /// name is best-effort, as the launch's other writes are, and the next launch checks again.
    static func activeListening(_ positions: PositionRepository) async throws(StorageError) -> String? {
        guard let bookID = try await positions.activeListeningBookID() else { return nil }
        guard try await positions.position(bookID: bookID, kind: .listening) != nil else {
            try? await positions.setActiveListening(bookID: nil)
            return nil
        }
        return bookID
    }

    /// The speed of the first enabled config with a key, else 1×.
    static func firstUsableSpeed(_ configs: [StoredCloudConfig]) -> Double {
        configs.first { $0.isEnabled && $0.keyFingerprint != nil }?.speed ?? PlaybackRate.normal
    }

    /// What playback would ask for now (design-2 §1.8): the voice of every enabled Azure
    /// config with a key, each at its own speed (`AzureVoiceConfig.atSpeed`, the scheduler's
    /// roster rule; requests-6 decision 49). Retention gives every other group (an old
    /// speed, old voice settings, a voice no config has) no resume reserve and evicts it
    /// first under the size cap. The consent does not enter into it: withdrawing it stops
    /// requests, not what the stored audio is worth.
    static func currentFingerprints(_ configs: [StoredCloudConfig]) -> Set<VoiceFingerprint> {
        Set(configs.compactMap { config in
            guard config.isEnabled, config.keyFingerprint != nil, let voice = StoredConfigShape(config).voice else {
                return nil
            }
            return voice.atSpeed(config.speed ?? PlaybackRate.normal).fingerprint
        })
    }

    // MARK: - Step 6

    /// Follows the tables whose changes steer the listening layer: settings and configs
    /// (pushed, see `push`), replacement rules (the library prepares TTS text again) and
    /// positions (retention's resume reserve, and the rows `positions()` and
    /// `latestActivity()` share); and the coordinator's speeds, which the player and a remote
    /// command can change (`keepSpeeds`). Each table through `storage`, so a read failure
    /// does not end the following.
    ///
    /// The cloud consent is not followed: only `giveCloudConsent` and `withdrawCloudConsent`
    /// write it, and they push the configs themselves. Following it as well let a value read
    /// before one of them (the launch's nil, arriving late) take the configs away again
    /// after `giveCloudConsent` had returned.
    private func observeStores() {
        let settings = observeSettings()
        let repositories = (configs: database.cloudConfigs, rules: database.replacementRules, positions: database.positions)
        let configs = storage.lasting { repositories.configs.observe() }
        let rules = storage.lasting { repositories.rules.observe() }
        let positions = storage.lasting { repositories.positions.observeAll(limit: Self.everyBook) }
        let positionRows = positionRows
        let snapshots = coordinator.snapshots()
        observers = [
            Task { [weak self] in
                for await values in settings {
                    guard let self else { return }
                    latestSettings = values
                    settingsValues.yield(values)
                    await push(values)
                }
            },
            Task { [weak self] in
                for await list in configs { await self?.push(list) }
            },
            Task { [weak self] in
                for await list in rules { await self?.push(list) }
            },
            Task { [weak self] in
                var listening: [SavedPosition]?
                for await rows in positions {
                    positionRows.yield(rows)
                    // The resume reserve follows the listening rows only.
                    guard rows.listening != listening else { continue }
                    listening = rows.listening
                    await self?.scheduler.setResumePositions(
                        Self.resumePositions(Array(rows.listening.prefix(Self.resumeReserveBooks))))
                }
            },
            Task { [weak self] in
                for await _ in snapshots { await self?.keepSpeeds() }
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
    /// The Azure voice lists last fetched, one file per region host (design-2 §7.4):
    /// public data, no key.
    let voiceLists: URL

    init(_ applicationSupport: URL) {
        database = applicationSupport.appendingPathComponent("NovelHere.sqlite")
        audio = applicationSupport.appendingPathComponent("Audio", isDirectory: true)
        books = applicationSupport.appendingPathComponent("Books", isDirectory: true)
        fonts = applicationSupport.appendingPathComponent("Fonts", isDirectory: true)
        themes = applicationSupport.appendingPathComponent("Themes", isDirectory: true)
        voiceLists = applicationSupport.appendingPathComponent("VoiceLists", isDirectory: true)
    }

    /// The cached voice list of `host` (lowercased; a host has no path characters).
    func voiceList(host: String) -> URL {
        let name = host.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        return voiceLists.appendingPathComponent(name + ".json")
    }
}
