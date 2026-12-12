import Foundation
import Listening
import ListeningContracts
import Storage

/// The screens the root puts over the tabs on its own (PLAN 10 "First run").
enum OnboardingScreen: String, Identifiable {
    /// No books (or only the sample books this launch adds, decision 116), no configs, never
    /// dismissed: add an Azure voice or start with on-device voices.
    case firstRun
    /// Before the first cloud use (PLAN 14: App Review 5.1.2(i)).
    case consent

    var id: Self { self }
}

/// What the first-run and consent decisions have seen so far in this launch.
struct OnboardingState {
    var hasBooks: Bool?
    var hasConfigs: Bool?
    var hasDecidedFirstRun = false
    /// The configs that could reach the cloud as last received; nil before the first list.
    var usableConfigIDs: Set<String>?
    /// This launch adds the sample books to an empty shelf (decision 116): the first run
    /// counts the shelf as empty, as it was.
    var addsSampleBooks = false
}

// When the first-run and consent screens appear, and what their buttons do. The facade
// enforces the consent (nothing reaches the cloud without it); this only asks for it.
extension AppModel {
    /// Kept in the app's defaults: the first-run screen is shown until the user picks one of
    /// its ways in (and not again after a book or a config exists).
    static let firstRunDismissedKey = "firstRunDismissed"

    /// Configs are set up and enabled, and the user has not agreed: the cloud stays unused.
    /// 听书, the full player and the settings say so and present the consent themselves
    /// (`cloudConsentSheet`), since they may be inside another sheet.
    var needsCloudConsent: Bool {
        cloudConsent == nil && !Self.usableConfigIDs(configs).isEmpty
    }

    /// A config can reach the cloud and the user agreed: cloud audio can be bought.
    var canUseCloudVoice: Bool {
        cloudConsent != nil && !Self.usableConfigIDs(configs).isEmpty
    }

    /// The consent screen's agree button.
    func giveCloudConsent() async throws(StorageError) {
        try await services.giveCloudConsent()
        if onboarding == .consent { onboarding = nil }
    }

    /// The consent screen's "not now": the configs stay stored and unused until the user
    /// agrees later (settings, or a voice added or enabled again).
    func declineCloudConsent() {
        if onboarding == .consent { onboarding = nil }
    }

    /// The privacy setting's withdrawal: no new cloud request once this returns.
    func withdrawCloudConsent() async throws(StorageError) {
        try await services.withdrawCloudConsent()
    }

    /// Either way into the app from the first-run screen.
    func dismissFirstRun() {
        defaults.set(true, forKey: Self.firstRunDismissedKey)
        if onboarding == .firstRun { onboarding = nil }
    }

    // MARK: - Streams

    func booksChanged() {
        onboardingState.hasBooks = !books.isEmpty
        decideFirstRun()
    }

    /// A config that can reach the cloud appeared (imported or enabled) without the consent:
    /// ask for it. The list at launch asks nothing; 听书 shows `needsCloudConsent` instead.
    func configsChanged() {
        onboardingState.hasConfigs = !configs.isEmpty
        let usable = Self.usableConfigIDs(configs)
        if let known = onboardingState.usableConfigIDs, cloudConsent == nil, !usable.subtracting(known).isEmpty {
            onboarding = .consent
        }
        onboardingState.usableConfigIDs = usable
        decideFirstRun()
    }

    func cloudConsentChanged() {
        if cloudConsent != nil, onboarding == .consent { onboarding = nil }
    }

    /// Once per launch, when both lists have arrived.
    private func decideFirstRun() {
        guard !onboardingState.hasDecidedFirstRun, let hasBooks = onboardingState.hasBooks,
              let hasConfigs = onboardingState.hasConfigs else { return }
        onboardingState.hasDecidedFirstRun = true
        let isShelfEmpty = !hasBooks || onboardingState.addsSampleBooks
        var shows = isShelfEmpty && !hasConfigs && !defaults.bool(forKey: Self.firstRunDismissedKey)
        #if DEBUG
            if DebugLaunch.forcesFirstRun(defaults) { shows = true }
        #endif
        if shows, onboarding == nil { onboarding = .firstRun }
    }

    /// The configs the scheduler would use with the consent: enabled, supported, with a key.
    private static func usableConfigIDs(_ configs: [ConfigSummary]) -> Set<String> {
        Set(configs.filter { $0.isEnabled && $0.unsupportedReason == nil && $0.hasKey }.map(\.id))
    }
}
