import Foundation
import Listening
import ListeningCoordinator
import OSLog
import UIKit

// The menu of NovelHere's icon on the Home Screen (decision 78): kept up to date while the
// app runs, and its actions carried out.
extension AppModel {
    private static let homeScreenLogger = Logger(subsystem: "com.chriszhong.NovelHere", category: "HomeScreen")

    /// Sets the icon's menu from the shelf, the positions and what is open, when it changed.
    /// Called whenever one of them changes and when the app goes to the background (the
    /// sleep timer's length may have changed on Settings → Siri Shortcuts). The system keeps
    /// the items across launches; an app that never runs again keeps the last ones.
    func updateHomeScreenMenu() {
        // Before the first list and positions, the menu would say there is nothing to play.
        guard launchedServices != nil, hasReceivedBooks, let storedPositions else { return }
        let snapshot = nowPlaying
        let menu = HomeScreenMenu.make(
            openBookID: snapshot.book?.bookID, activeBookID: snapshot.activeBookID,
            isPlaying: Self.isAudible(snapshot.state), positions: storedPositions, books: books,
            sleepMinutes: SleepTimerLength(defaults: defaults).minutes)
        guard menu != homeScreenMenu || !hasSetHomeScreenMenu else { return }
        homeScreenMenu = menu
        hasSetHomeScreenMenu = true
        #if DEBUG
            Self.homeScreenLogger.info("Menu: \(menu.map { "Continue Listening, “\($0.bookTitle)”" } ?? "no actions", privacy: .private)")
        #endif
        UIApplication.shared.shortcutItems = menu?.shortcutItems ?? []
    }

    /// Carries out an action chosen on the icon's menu, once launched. While audio is heard,
    /// what plays goes on untouched: Continue Listening does nothing more, and Sleep Timer
    /// only sets the timer. Otherwise both play what "Audiobook Continue" plays, and Sleep
    /// Timer then sets the timer. Sleep Timer shows the player, where the timer counts down.
    /// A failure to play shows in the player as any play's does (`lastError`), and sets no
    /// timer; with nothing to continue (a menu left from before), nothing happens.
    func perform(_ action: HomeScreenAction) async {
        guard let services = try? await ready() else { return }
        // The coordinator's own state, not the mirror, which may not have caught up (C5).
        if Self.isAudible(services.coordinator.snapshot.state) {
            Self.homeScreenLogger.info("\(action.logName, privacy: .public): already playing")
        } else {
            do {
                let plan = try await ContinueListeningIntent.plan(services)
                _ = try await plan.run(services)
            } catch {
                Self.homeScreenLogger.info("\(action.logName, privacy: .public): not played (\(String(describing: error), privacy: .public))")
                mirrorSnapshotNow()
                return
            }
            Self.homeScreenLogger.info("\(action.logName, privacy: .public): playing")
        }
        if action == .sleepTimer {
            await services.coordinator.setSleepTimer(.minutes(SleepTimerLength(defaults: defaults).minutes))
            showPlayerForHomeScreen()
        }
        mirrorSnapshotNow()
    }

    /// The player, where the sleep timer counts down: the reader's own (the root's sheet
    /// cannot come up over the reader), else the root's, unless a first-run or consent
    /// screen is up.
    private func showPlayerForHomeScreen() {
        if reader != nil {
            readerPlayerRequest &+= 1
        } else if onboarding == nil {
            isFullPlayerPresented = true
        }
    }
}

extension HomeScreenAction {
    fileprivate var logName: String {
        switch self {
        case .continueListening: "Home Screen Continue Listening"
        case .sleepTimer: "Home Screen Sleep Timer"
        }
    }
}

extension HomeScreenMenu {
    /// The items, in the app's language: Continue Listening first, nearest the icon.
    var shortcutItems: [UIApplicationShortcutItem] {
        [
            UIApplicationShortcutItem(
                type: HomeScreenAction.continueListening.rawValue,
                localizedTitle: String(
                    localized: "Continue Listening",
                    comment: "Home Screen: the action on NovelHere's icon menu that plays the book listened to (the active listening), else the book read last (decisions 78, 91)."),
                localizedSubtitle: bookTitle, icon: UIApplicationShortcutIcon(systemImageName: "play.fill")),
            UIApplicationShortcutItem(
                type: HomeScreenAction.sleepTimer.rawValue,
                localizedTitle: String(
                    localized: "Sleep Timer",
                    comment: "Home Screen: the action on NovelHere's icon menu that plays what Continue Listening plays and stops after the sleep timer's length (decisions 78, 91)."),
                localizedSubtitle: Self.sleepSubtitle(minutes: sleepMinutes),
                icon: UIApplicationShortcutIcon(systemImageName: "moon.zzz")),
        ]
    }

    /// "Stop after 15 min".
    static func sleepSubtitle(minutes: Int) -> String {
        let time = PlayerFormat.minutes(minutes, width: .abbreviated)
        return String(
            localized: "Stop after \(time)",
            comment: "Home Screen: under Sleep Timer on NovelHere's icon menu; the length set on Settings → Siri Shortcuts, as “15 min” (decision 78).")
    }
}
