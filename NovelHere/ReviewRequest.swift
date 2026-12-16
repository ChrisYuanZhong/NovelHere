import StoreKit
import SwiftUI

struct ReviewPolicy {
    static let current = ReviewPolicy()
    var enabled = true
    var sessionSeconds: TimeInterval = 300
    var launchMilestones = [3, 10, 20]
    var minimumDaysBetweenAttempts = 7
    var initialPeriodDays = 365
    var recurringIntervalDays = 125
    var delaySeconds: TimeInterval = 1
    var settingsTitle: LocalizedStringKey = "Write a Review"
    var settingsURL: URL? = URL(string: "https://apps.apple.com/app/id6846548832?action=write-review")

    private let launchKey = "review.launches"
    private let firstKey = "review.firstAttempt"
    private let dateKey = "review.lastAttempt"
    private let attemptedKey = "review.lastAttemptedLaunch"

    func recordLaunch(in defaults: UserDefaults) {
        guard enabled else { return }
        defaults.set(defaults.integer(forKey: launchKey) + 1, forKey: launchKey)
    }

    // Carry missed milestones forward, but never queue a backlog of prompts.
    private func isDue(in defaults: UserDefaults, now: Date) -> Bool {
        guard enabled else { return false }
        if let last = defaults.object(forKey: dateKey) as? Date {
            let first = defaults.object(forKey: firstKey) as? Date ?? last
            let anniversary = first.addingTimeInterval(Double(initialPeriodDays) * 86400)
            if now >= anniversary {
                return last < anniversary || now.timeIntervalSince(last) >= Double(recurringIntervalDays) * 86400
            }
            guard now.timeIntervalSince(last) >= Double(minimumDaysBetweenAttempts) * 86400 else { return false }
        }
        let launch = defaults.integer(forKey: launchKey)
        let attempted = defaults.integer(forKey: attemptedKey)
        return launchMilestones.contains { $0 > attempted && $0 <= launch }
    }

    func qualifies(seconds: TimeInterval, in defaults: UserDefaults, now: Date = .now) -> Bool {
        seconds >= sessionSeconds && isDue(in: defaults, now: now)
    }

    // StoreKit doesn't report whether the request appeared or was answered.
    func takeAttempt(in defaults: UserDefaults, now: Date = .now) -> Bool {
        guard isDue(in: defaults, now: now) else { return false }
        if defaults.object(forKey: firstKey) == nil {
            defaults.set(defaults.object(forKey: dateKey) as? Date ?? now, forKey: firstKey)
        }
        defaults.set(now, forKey: dateKey)
        defaults.set(defaults.integer(forKey: launchKey), forKey: attemptedKey)
        return true
    }
}

struct ReaderReviewRequest: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.requestReview) private var requestReview
    @State private var started: ContinuousClock.Instant?
    @State private var elapsed: Duration = .zero
    @State private var pending: Task<Void, Never>?
    private let policy = ReviewPolicy.current

    private var idle: Bool {
        phase == .active && model.selectedTab == .library && model.reader == nil &&
        !model.isImportingBook && !model.isFullPlayerPresented && model.onboarding == nil && !model.playing.offersPause
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: phase) {
                if let started { elapsed += started.duration(to: .now) }
                started = phase == .active && model.reader != nil ? .now : nil
            }
            .onChange(of: model.reader, initial: true) { old, new in
                pending?.cancel()
                if let started { elapsed += started.duration(to: .now) }
                let seconds = Double(elapsed.components.seconds)
                elapsed = .zero
                started = new != nil && phase == .active ? .now : nil
                guard old != nil, new == nil,
                      policy.qualifies(seconds: seconds, in: model.defaults), idle else { return }
                pending = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(policy.delaySeconds))
                    guard !Task.isCancelled, idle,
                          let window = UIApplication.shared.connectedScenes
                            .compactMap({ $0 as? UIWindowScene })
                            .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
                          window.rootViewController?.presentedViewController == nil,
                          policy.takeAttempt(in: model.defaults) else { return }
                    requestReview()
                }
            }
            .onChange(of: idle) { if !idle { pending?.cancel() } }
            .onDisappear { pending?.cancel() }
    }
}
