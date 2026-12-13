import CoreModel
import Foundation
import Listening
import ListeningContracts
import Observation
import SwiftUI
import TTSConfig

/// Everything an OpenAI-compatible server's setup holds (decision 96), from the server to
/// the name and Add: the address and the optional key (page 1, checked against the
/// server's model list), the model, the voice and its list, Play Sample and Advanced (page
/// 2, whose Next checks that the server speaks with that model and voice), and the name
/// (page 3). The typed key lives only here, as in the Azure setup: never logged, written
/// only to the Keychain on Add, and cleared when the setup closes.
@Observable
@MainActor
final class OpenAICompatibleSetupModel {
    enum CheckState: Equatable {
        case idle
        case checking
        case failed(CloudCallFailure)
    }

    @ObservationIgnored let finish: () -> Void

    // MARK: Page 1

    var address = "" {
        didSet { if address != oldValue { isChecked = false } }
    }
    /// Optional: many servers take none.
    var key = "" {
        didSet {
            guard key != oldValue else { return }
            isChecked = false
            sample.forgetSamples()
        }
    }
    private(set) var check = CheckState.idle
    var showsConsent = false
    var showsVoicePage = false
    /// What's an OpenAI-Compatible Server? is pushed over page 1 (decision 124).
    var showsGuide = false
    /// The key field's text: the key, but empty while a page is pushed over page 1, as in
    /// the Azure setup (`AzureSetupModel.keyFieldText` says why: Password AutoFill offers
    /// to save a secure field's text when the field leaves the window).
    var keyFieldText: String {
        get { isPage1Covered ? "" : key }
        set { if !isPage1Covered { key = newValue } }
    }
    /// The key field shows a key: swiping the sheet away would offer to save it.
    var keyFieldHoldsKey: Bool { !keyFieldText.isEmpty }
    private var isPage1Covered: Bool { showsConsent || showsVoicePage || showsGuide }
    @ObservationIgnored private var isChecked = false
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    /// What the server said about itself on the last check.
    private(set) var info: OpenAICompatibleServerInfo?

    // MARK: Page 2

    var modelName = "" {
        didSet { if modelName != oldValue { voiceCheck = .idle; updateSuggestedName() } }
    }
    /// The name sent as `voice`.
    var voice = "" {
        didSet { if voice != oldValue { voiceCheck = .idle; updateSuggestedName() } }
    }
    var voiceChoices: [OpenAICompatibleVoiceConfig.VoiceChoice] = [] {
        didSet { updateSuggestedName() }
    }
    var options = OpenAICompatibleOptionValues() {
        didSet { if options != oldValue { voiceCheck = .idle } }
    }
    let sample = SampleSession(wording: OpenAICompatibleText.message)
    /// Page 2's Next: a sample made, not played, to see that the server speaks with this
    /// model and voice.
    private(set) var voiceCheck = CheckState.idle
    var showsNamePage = false
    @ObservationIgnored private var voiceCheckTask: Task<Void, Never>?

    // MARK: Page 3

    var name = "" {
        didSet { if name != suggestedName { nameWasEdited = true } }
    }
    @ObservationIgnored private var nameWasEdited = false
    @ObservationIgnored private var suggestedName = ""
    private(set) var isAdding = false
    var addFailure: String?

    init(finish: @escaping () -> Void) {
        self.finish = finish
    }

    // MARK: - Page 1

    var isChecking: Bool { check == .checking }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Next is enabled: an address that can be one, and no check running.
    var canGoOn: Bool {
        !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isChecking
    }

    /// The address as it will be used ("http://host:8000/v1"), nil while it can't be one.
    var normalizedAddress: String? { OpenAICompatibleVoiceConfig.normalizedBaseURL(address) }

    /// An http address: the book's text, and the key when one is given, would be sent
    /// unencrypted.
    var isUnencrypted: Bool { normalizedAddress?.lowercased().hasPrefix("http://") == true }

    /// What is said under an http address; nil for an https one, or while there is none.
    var unencryptedWarning: String? {
        guard isUnencrypted else { return nil }
        return trimmedKey.isEmpty
            ? String(localized: "This address isn't https, so the book's text is sent unencrypted. Use it only on a network you trust.", comment: "OpenAI-compatible setup: an http address without a key.")
            : String(localized: "This address isn't https, so the book's text and the key are sent unencrypted. Use it only on a network you trust.", comment: "OpenAI-compatible setup: an http address with a key.")
    }

    /// The failure to show under the address, or under the key.
    func failure(aboutTheKey: Bool) -> String? {
        guard case .failed(let failure) = check, OpenAICompatibleText.isAboutTheKey(failure) == aboutTheKey else {
            return nil
        }
        return OpenAICompatibleText.message(failure)
    }

    /// Page 1's Next: the consent first if it is missing (nothing is sent before it), then
    /// the server's model list (and its voice list, when it has one). Success pushes page 2.
    func goOn(_ model: AppModel) {
        guard canGoOn else { return }
        if isChecked, info != nil {
            showsVoicePage = true
            return
        }
        guard model.cloudConsent != nil else {
            showsConsent = true
            return
        }
        startCheck(model)
    }

    func consentGiven(_ model: AppModel) {
        showsConsent = false
        startCheck(model)
    }

    func consentDeclined() {
        showsConsent = false
    }

    private func startCheck(_ model: AppModel) {
        let address = address
        let key = trimmedKey
        check = .checking
        checkTask?.cancel()
        checkTask = Task {
            do throws(CloudCallFailure) {
                let info = try await model.services.checkOpenAICompatibleServer(address: address, key: key)
                guard !Task.isCancelled else { return }
                checked(info)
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
                if let message = OpenAICompatibleText.message(error) {
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }

    func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        if isChecking { check = .idle }
        cancelVoiceCheck()
    }

    /// Page 2's check stops: Back from page 2, or the setup closes.
    func cancelVoiceCheck() {
        voiceCheckTask?.cancel()
        voiceCheckTask = nil
        if voiceCheck == .checking { voiceCheck = .idle }
    }

    /// The server answered: its models and voices fill page 2, keeping what was chosen when
    /// the server still has it. After a change of server, a model or voice list that only
    /// came from the previous server's lists is replaced; one the user typed or edited is
    /// kept.
    private func checked(_ info: OpenAICompatibleServerInfo) {
        let previous = self.info
        let sameServer = previous?.baseURL == info.baseURL
        self.info = info
        check = .idle
        isChecked = true
        let models = OpenAICompatibleText.sortedModels(info.models ?? [])
        if modelName.isEmpty || (!models.isEmpty && !models.contains(modelName) && !sameServer) {
            modelName = models.first ?? modelName
        } else if models.isEmpty, !sameServer, previous?.models?.contains(modelName) == true {
            modelName = ""
        }
        if let listed = info.voices, !listed.isEmpty {
            if !sameServer || voiceChoices.isEmpty { voiceChoices = listed }
        } else if voiceChoices.isEmpty || (!sameServer && previous?.voices == voiceChoices) {
            voiceChoices = OpenAICompatibleText.openAIVoiceChoices
        }
        if voice.isEmpty || !voiceChoices.contains(where: { $0.name == voice }) {
            voice = voiceChoices.first?.name ?? ""
        }
        showsVoicePage = true
    }

    // MARK: - Page 2

    /// The models the server listed, speech models first; empty when it has no list.
    /// The server's models once checked (empty: it doesn't list them); nil before.
    var models: [String]? { info.map { OpenAICompatibleText.sortedModels($0.models ?? []) } }

    /// The name shown for the chosen voice.
    var voiceDisplayName: String {
        voiceChoices.first { $0.name == voice }?.display ?? voice
    }

    /// The voice as it would be saved and sampled.
    var draft: OpenAICompatibleVoiceConfig? {
        guard let baseURL = info?.baseURL else { return nil }
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let voice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, !voice.isEmpty else { return nil }
        let config = OpenAICompatibleVoiceConfig(
            baseURL: baseURL, model: model, voice: voice, voiceChoices: voiceChoices, usesKey: !trimmedKey.isEmpty)
        return options.applied(to: config)
    }

    /// The sample's text, in the app's language.
    var sampleText: String {
        SampleRequest.text(forLanguage: AzureSetupText.appLanguage)
    }

    private var sampleRequest: SampleRequest? {
        draft.map { SampleRequest(config: $0, text: sampleText, key: .unsaved(trimmedKey)) }
    }

    func sampleCharacters(_ model: AppModel) -> Int? {
        sampleRequest.map(model.services.sampleCountedCharacters)
    }

    /// Play Sample: one request, only when tapped; tapping again stops it.
    func toggleSample(_ model: AppModel) {
        if sample.isActive {
            sample.stop()
            return
        }
        guard let sampleRequest else { return }
        sample.play(sampleRequest, model: model) { [weak self] in self?.showsConsent = true }
    }

    var isCheckingVoice: Bool { voiceCheck == .checking }

    var voiceCheckFailure: String? {
        guard case .failed(let failure) = voiceCheck else { return nil }
        return OpenAICompatibleText.message(failure)
    }

    var canFinishVoice: Bool { draft != nil && !isCheckingVoice }

    /// Page 2's Next: the server must speak with this model and voice before it is added.
    /// A sample made of the same settings (played or not) is the proof; otherwise one is
    /// made now, kept for Play Sample, and not played.
    func finishVoice(_ model: AppModel) {
        guard canFinishVoice, let sampleRequest else { return }
        sample.stop()
        if sample.hasSample(of: sampleRequest) {
            showsNamePage = true
            return
        }
        voiceCheck = .checking
        voiceCheckTask?.cancel()
        voiceCheckTask = Task {
            do throws(CloudCallFailure) {
                try await sample.prepare(sampleRequest, model: model)
                guard !Task.isCancelled else { return }
                voiceCheck = .idle
                showsNamePage = true
            } catch .needsConsent {
                voiceCheck = .idle
                showsConsent = true
            } catch .canceled {
                voiceCheck = .idle
            } catch {
                voiceCheck = Task.isCancelled ? .idle : .failed(error)
                if let message = voiceCheckFailure { AccessibilityNotification.Announcement(message).post() }
            }
        }
    }

    private func updateSuggestedName() {
        suggestedName = OpenAICompatibleText.defaultName(
            voice: voiceDisplayName, model: modelName.trimmingCharacters(in: .whitespacesAndNewlines))
        if !nameWasEdited { name = suggestedName }
    }

    // MARK: - Page 3

    var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft != nil && !isAdding
    }

    /// Add: the key (if any) to the Keychain and the row through the facade, the key
    /// cleared here, and the setup ends.
    func add(_ model: AppModel) {
        guard canAdd, let draft else { return }
        isAdding = true
        let setup = OpenAICompatibleVoiceSetup(
            name: name, key: trimmedKey, config: draft, firstRequestSize: options.effectiveFirstRequestSize,
            laterRequestSize: options.laterRequestSize, requestsPerMinute: options.requestsPerMinute,
            monthlyAllowance: options.monthlyAllowance)
        Task {
            defer { isAdding = false }
            do throws(ConfigSaveFailure) {
                _ = try await model.services.addOpenAICompatibleVoice(setup)
                close()
                finish()
            } catch {
                addFailure = AzureSetupText.message(error)
            }
        }
    }

    /// The setup ends (Cancel, swipe-down, Add): checks and the sample stop, the key goes.
    func close() {
        cancelCheck()
        sample.stop()
        key = ""
    }
}
