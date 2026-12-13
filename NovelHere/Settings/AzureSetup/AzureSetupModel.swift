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
    enum CheckState: Equatable {
        case idle
        /// Page 1's Next is checking the key with this region ("Checking the key with
        /// East Asia…").
        case checking(regionName: String)
        case failed(CloudCallFailure)
    }

    /// UserDefaults: the region last used, an id and nothing else (design-2 §7.2 "Recent").
    static let recentRegionKey = "azureSetup.recentRegion"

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
    /// How to Get a Key (decision 114), in English; in Chinese the row opens a web page.
    var showsKeyGuide = false
    /// The key field's text: the key, but empty while a page is pushed over page 1.
    ///
    /// Password AutoFill treats every secure field as a password, whatever its content type,
    /// and when the field leaves the window (a page pushed over it, the sheet swiped away)
    /// it reads the field's text and offers to save a non-empty one in Passwords, which
    /// would sync the key through iCloud Keychain. An empty field offers nothing. So the
    /// field is empty before a push takes it off the screen, shows the key again (masked)
    /// when the user comes back, and the sheet can't be swiped away while it holds a key
    /// (`keyFieldHoldsKey`). Back to the provider list clears the key first (`close()`).
    var keyFieldText: String {
        get { isPage1Covered ? "" : key }
        set { if !isPage1Covered { key = newValue } }
    }
    /// The key field shows a key: swiping the sheet away would offer to save it.
    var keyFieldHoldsKey: Bool { !keyFieldText.isEmpty }
    private var isPage1Covered: Bool { showsConsent || showsRegionList || showsVoicePage || showsKeyGuide }
    /// Region and key as they are now passed the check: Next goes on without asking again.
    @ObservationIgnored private var isChecked = false
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    // MARK: Page 2

    private(set) var catalog: AzureVoiceCatalog?
    private(set) var voice: AzureVoiceInfo?
    var options = AzureOptionValues()
    var showsNamePage = false
    /// Play Sample; a sample made in this sheet is replayed for free.
    let sample = SampleSession()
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

    init(defaults: UserDefaults = .standard, finish: @escaping () -> Void) {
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
        } else if let first = catalog.defaultVoice(appLocale: AzureSetupText.voiceLocale) {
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
    var sampleText: String? { voice.flatMap { SampleRequest.text(for: $0, speakingLanguage: options.speakingLanguage) } }

    /// What a sample would bill, for the footnote.
    func sampleCharacters(_ model: AppModel) -> Int? {
        guard let draft, let sampleText else { return nil }
        return model.services.sampleCountedCharacters(SampleRequest(config: draft, text: sampleText, key: .unsaved("")))
    }

    /// Play Sample: one request, only when tapped (design-2 §7.5); tapping again stops it. A
    /// new voice starts at 1× (requests-6 decision 49): the sample is at the request's 1×.
    func toggleSample(_ model: AppModel) {
        if sample.isActive {
            sample.stop()
            return
        }
        guard let draft, let sampleText else { return }
        let request = SampleRequest(config: draft, text: sampleText, key: .unsaved(trimmedKey))
        sample.play(request, model: model) { [weak self] in self?.showsConsent = true }
    }

    // MARK: - Page 3

    var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft != nil && !isAdding
    }

    /// Add: the voice is saved through the facade (the key to the Keychain, then the row,
    /// which holds no key), the key is cleared here, and the setup ends.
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
        sample.stop()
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

#if DEBUG
    enum SetupLog {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "AzureSetup")
    }
#endif
