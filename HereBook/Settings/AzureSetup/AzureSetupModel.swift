import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import Observation
import OSLog
import SwiftUI
import TTSConfig
import TTSControl

/// Everything the Azure setup's pages hold (design-2 §7.2–7.7), from Region and Key to the
/// name and Add. The typed key lives only here: never logged, never written anywhere but
/// the Keychain on Add (through the facade), and cleared on Cancel and after Add (§7.3).
/// Every network call goes through the facade's one path, which refuses without consent
/// (§7.4); the pages ask for consent first.
@Observable
@MainActor
final class AzureSetupModel {
    /// How the pages are shown: in the Add Voice sheet (after the provider list), or pushed
    /// into the first-run screen's own stack.
    enum Presentation {
        case sheet
        case pushed
    }

    enum CheckState: Equatable {
        case idle
        /// Page 1's Next is checking the key with this region ("Checking the key with
        /// East Asia…").
        case checking(regionName: String)
        case failed(CloudCallFailure)
    }

    enum SampleState: Equatable {
        case idle
        case loading
        case failed(CloudCallFailure)
    }

    /// UserDefaults: the region last used, an id and nothing else (design-2 §7.2 "Recent").
    static let recentRegionKey = "azureSetup.recentRegion"

    let presentation: Presentation
    /// What happens after Add: close the sheet, or leave the first-run screen.
    @ObservationIgnored let finish: () -> Void

    // MARK: Page 1

    var region: AzureRegionChoice? {
        didSet { if region != oldValue { isChecked = false } }
    }
    /// The key as typed (trimmed on use).
    var key = "" {
        didSet { if key != oldValue { isChecked = false } }
    }
    private(set) var check = CheckState.idle
    /// The consent page is pushed over page 1 (Next without consent).
    var showsConsent = false
    var showsRegionList = false
    var showsVoicePage = false
    /// Region and key as they are now passed the check: Next goes on without asking again.
    @ObservationIgnored private var isChecked = false
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    // MARK: Page 2

    private(set) var catalog: AzureVoiceCatalog?
    private(set) var voice: AzureVoiceInfo?
    var options = AzureOptionValues()
    var showsNamePage = false
    private(set) var sample = SampleState.idle
    let samplePlayer = SamplePlayer()
    /// Samples made in this sheet, by what they were made of: a replay costs nothing.
    @ObservationIgnored private var samples: [String: SampleAudio] = [:]
    @ObservationIgnored private var sampleTask: Task<Void, Never>?
    /// Options the last voice chosen didn't have were reset.
    private(set) var optionsWereReset = false

    // MARK: Page 3

    var name = "" {
        didSet { if name != suggestedName { nameWasEdited = true } }
    }
    @ObservationIgnored private var nameWasEdited = false
    @ObservationIgnored private var suggestedName = ""
    private(set) var isAdding = false
    var addFailure: String?

    init(presentation: Presentation, defaults: UserDefaults = .standard, finish: @escaping () -> Void) {
        self.presentation = presentation
        self.finish = finish
        recent = defaults.string(forKey: Self.recentRegionKey).flatMap(Self.choice(fromID:))
        self.defaults = defaults
        #if DEBUG
            SetupLog.logger.debug("AzureSetupModel init")
        #endif
    }

    deinit {
        #if DEBUG
            SetupLog.logger.debug("AzureSetupModel deinit")
        #endif
    }

    @ObservationIgnored private let defaults: UserDefaults
    /// The region used last, for the list's Recent section.
    let recent: AzureRegionChoice?

    // MARK: - Page 1

    var isChecking: Bool {
        if case .checking = check { true } else { false }
    }

    /// Next is enabled: a region, a key, and no check running.
    var canGoOn: Bool {
        guard let region, region.host != nil else { return false }
        return !trimmedKey.isEmpty && !isChecking
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The failure to show under the region field, or under the key field.
    func failure(under field: CloudCallFailure.Field) -> String? {
        guard case .failed(let failure) = check, failure.field == field else { return nil }
        return AzureSetupText.message(failure)
    }

    /// Page 1's Next: the consent first if it is missing (nothing is sent before it), then
    /// the check, which fetches the region's voice list with the key (one request that
    /// bills nothing). Success pushes page 2.
    func goOn(_ model: AppModel) {
        guard canGoOn else { return }
        if isChecked, catalog != nil {
            showsVoicePage = true
            return
        }
        guard model.cloudConsent != nil else {
            showsConsent = true
            return
        }
        startCheck(model)
    }

    /// The consent page's Agree: back to page 1, and the check runs at once.
    func consentGiven(_ model: AppModel) {
        showsConsent = false
        startCheck(model)
    }

    /// The consent page's Not Now: back to page 1, nothing sent.
    func consentDeclined() {
        showsConsent = false
    }

    private func startCheck(_ model: AppModel) {
        guard let region else { return }
        let key = trimmedKey
        check = .checking(regionName: AzureSetupText.regionName(region))
        checkTask?.cancel()
        checkTask = Task {
            do throws(CloudCallFailure) {
                let catalog = try await model.services.fetchAzureVoices(region: region, key: key)
                guard !Task.isCancelled else { return }
                model.keep(catalog)
                checked(catalog, region: region)
            } catch .needsConsent {
                check = .idle
                showsConsent = true
            } catch .canceled {
                check = .idle
            } catch {
                guard !Task.isCancelled else {
                    check = .idle
                    return
                }
                check = .failed(error)
                if let message = AzureSetupText.message(error) {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }

    /// Stops a check under way (the page is left, or the sheet closes): nothing is shown.
    func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        if isChecking { check = .idle }
    }

    private func checked(_ catalog: AzureVoiceCatalog, region: AzureRegionChoice) {
        self.catalog = catalog
        check = .idle
        isChecked = true
        defaults.set(region.id, forKey: Self.recentRegionKey)
        if let voice, let same = catalog.voice(named: voice.shortName) {
            self.voice = same
        } else if let first = catalog.defaultVoice {
            choose(first)
            optionsWereReset = false
        }
        showsVoicePage = true
    }

    // MARK: - Page 2

    /// The voice picked in the picker. Options it doesn't have are reset (the rules of the
    /// editor, design-2 §8.2), and the default name follows it until the name was edited.
    func choose(_ new: AzureVoiceInfo) {
        let reset = options.adapted(to: new)
        optionsWereReset = reset.wasReset
        options = reset.values
        voice = new
        suggestedName = AzureSetupText.defaultName(for: new)
        if !nameWasEdited { name = suggestedName }
    }

    /// The voice's settings as they would be saved and sampled: the region's host, the voice
    /// and its name, and the options.
    var draft: AzureVoiceConfig? {
        guard let region, let host = region.host, let voice else { return nil }
        return options.config(
            host: host, region: region.id, voice: voice.shortName, display: AzureSetupText.voiceName(voice))
    }

    /// The sample's text in the voice's language; nil when there is none for the voice.
    var sampleText: String? { voice.flatMap(SampleRequest.text(for:)) }

    /// What a sample would bill, for the footnote.
    func sampleCharacters(_ model: AppModel) -> Int? {
        guard let draft, let sampleText else { return nil }
        return model.services.sampleCountedCharacters(SampleRequest(config: draft, text: sampleText, key: .unsaved("")))
    }

    var isSampleLoading: Bool { sample == .loading }

    /// Play Sample: one request, only when tapped (design-2 §7.5); tapping again stops it.
    func toggleSample(_ model: AppModel) {
        if samplePlayer.isPlaying || isSampleLoading {
            stopSample()
            return
        }
        guard let draft, let sampleText else { return }
        let request = SampleRequest(config: draft, text: sampleText, key: .unsaved(trimmedKey))
        playSample(request, model: model) { [weak self] in self?.showsConsent = true }
    }

    func playSample(_ request: SampleRequest, model: AppModel, needsConsent: @escaping () -> Void) {
        sample = .loading
        sampleTask?.cancel()
        // A new voice starts at 1× (requests-6 decision 49): the sample is at the request's 1×.
        let cacheKey = Self.sampleKey(request, speed: request.speed)
        let samples = samples
        sampleTask = Task {
            do throws(CloudCallFailure) {
                let audio: SampleAudio
                if let kept = samples[cacheKey] {
                    audio = kept
                } else {
                    audio = try await model.services.playSample(request)
                }
                guard !Task.isCancelled else { return }
                self.samples[cacheKey] = audio
                sample = .idle
                try? await samplePlayer.play(audio) {
                    if AppModel.isAudible(model.nowPlaying.state) { await model.services.coordinator.pause() }
                }
            } catch .needsConsent {
                sample = .idle
                needsConsent()
            } catch .canceled {
                sample = .idle
            } catch {
                sample = Task.isCancelled ? .idle : .failed(error)
            }
        }
    }

    func stopSample() {
        sampleTask?.cancel()
        sampleTask = nil
        samplePlayer.stop()
        if sample == .loading { sample = .idle }
    }

    /// What makes a sample: the voice settings, the text and the speed it is sent at.
    static func sampleKey(_ request: SampleRequest, speed: Double) -> String {
        request.config.fingerprint.stableString + "|" + request.text + "|" + String(PlaybackRate.normalized(speed))
    }

    // MARK: - Page 3

    var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft != nil && !isAdding
    }

    /// Add: the voice is saved through the facade (the key to the Keychain, the redacted
    /// row), the key is cleared here, and the setup ends.
    func add(_ model: AppModel) {
        guard canAdd, let draft else { return }
        isAdding = true
        let setup = AzureVoiceSetup(
            name: name, key: trimmedKey, config: draft, firstRequestSize: options.firstRequestSize,
            laterRequestSize: options.laterRequestSize, tier: options.tier)
        Task {
            defer { isAdding = false }
            do throws(ConfigSaveFailure) {
                _ = try await model.services.addAzureVoice(setup)
                close()
                finish()
            } catch {
                addFailure = AzureSetupText.message(error)
            }
        }
    }

    /// The setup ends (Cancel, swipe-down, Add): the check and the sample stop and the key
    /// is cleared.
    func close() {
        cancelCheck()
        stopSample()
        key = ""
        #if DEBUG
            SetupLog.logger.info("AzureSetup closed: key.isEmpty == \(self.key.isEmpty, privacy: .public)")
        #endif
    }

    /// A region of the table, or a typed id the "Other Region…" field accepts.
    static func choice(fromID id: String) -> AzureRegionChoice? {
        if let region = AzureRegion.region(id: id) { return .listed(region) }
        return AzureRegion.isValidOtherID(id) ? .other(id: id) : nil
    }
}

/// The voice options of design-2 §7.6 as the setup and the editor show them.
struct AzureOptionValues: Equatable {
    /// −50…+50, step 5; 0 is the voice's own (no markup).
    var pitchPercent = 0
    var style: String?
    /// 0.1…2.0, step 0.1; 1 is the default (no attribute).
    var styleDegree = 1.0
    var role: String?
    /// A locale of the voice's speaking languages; nil is Automatic.
    var speakingLanguage: String?
    var outputFormat = AzureVoiceConfig.defaultOutputFormat
    var firstRequestSize = FirstRequestSize.defaultCharacters
    var laterRequestSize = RequestSize.defaultCharacters
    var tier = ConfigTier.unknown

    static let pitchRange = AzurePitch.range
    static let pitchStep = 5
    static let styleDegreeRange = AzureStyleDegree.range

    init() {}

    /// A saved voice's options.
    init(_ config: AzureVoiceConfig, summary: ConfigSummary) {
        pitchPercent = AzurePitch.percent(of: config.pitch) ?? 0
        style = config.style
        styleDegree = AzureStyleDegree.value(of: config.styleDegree) ?? 1
        role = config.role
        speakingLanguage = config.speakingLanguage
        outputFormat = config.outputFormat
        firstRequestSize = summary.firstRequestSize
        laterRequestSize = summary.requestSize
        tier = summary.tier
    }

    /// These options for `voice`: what it lacks is reset (style and strength, role,
    /// speaking language; the pitch for a Fixed Speed voice), as the editor does.
    func adapted(to voice: AzureVoiceInfo) -> (values: AzureOptionValues, wasReset: Bool) {
        var values = self
        var reset = false
        if let style, !voice.styles.contains(style) {
            values.style = nil
            values.styleDegree = 1
            reset = true
        }
        if let role, !voice.roles.contains(role) {
            values.role = nil
            reset = true
        }
        if let speakingLanguage,
           !voice.isMultilingual || !voice.speakingLanguages.contains(where: { $0.caseInsensitiveCompare(speakingLanguage) == .orderedSame }) {
            values.speakingLanguage = nil
            reset = true
        }
        if voice.isFixedSpeed, pitchPercent != 0 {
            values.pitchPercent = 0
            reset = true
        }
        return (values, reset)
    }

    /// The settings to save or sample.
    func config(host: String, region: String, voice: String, display: String) -> AzureVoiceConfig {
        AzureVoiceConfig(
            host: host, region: region, voice: voice,
            voiceChoices: [AzureVoiceConfig.VoiceChoice(name: voice, display: display)],
            style: style,
            styleDegree: style != nil && abs(styleDegree - 1) > 0.001 ? AzureStyleDegree.text(styleDegree) : nil,
            role: role, speakingLanguage: speakingLanguage,
            pitch: AzureVoiceConfig.supportsProsody(voice: voice) ? AzurePitch.text(percent: pitchPercent) : nil,
            outputFormat: outputFormat, maxRequestCharacters: laterRequestSize)
    }

    /// A saved config with these options in place of its own (the editor's Play Sample
    /// with its draft, decision 46).
    func applied(to config: AzureVoiceConfig) -> AzureVoiceConfig {
        var config = config
        config.style = style
        config.styleDegree = style != nil && abs(styleDegree - 1) > 0.001 ? AzureStyleDegree.text(styleDegree) : nil
        config.role = role
        config.speakingLanguage = speakingLanguage
        if AzurePitch.percent(of: config.pitch) != nil || pitchPercent != 0 {
            config.pitch = config.supportsProsody ? AzurePitch.text(percent: pitchPercent) : nil
        }
        config.outputFormat = outputFormat
        return config
    }
}

#if DEBUG
    enum SetupLog {
        nonisolated static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "AzureSetup")
    }
#endif
