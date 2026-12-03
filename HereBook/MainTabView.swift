import ListeningCoordinator
import SwiftUI

/// The root once launched (PLAN 10): 书架 / 听书 / 设置, the tab bar minimizing on scroll,
/// the mini player above it while the open book is listened to (decision 68), and everything
/// the root presents: the
/// reader as a full-screen cover (told the system's light or dark, since it sets its page's),
/// the full player as a sheet (opening large, as before requests-10), and the first-run and
/// consent screens. (A failed book import is the library's alert: every import goes through
/// `AppModel.bookImporter`.)
struct MainTabView: View {
    @Environment(AppModel.self) private var model
    /// The system's scheme, read here outside the reader's cover, which sets its own.
    @Environment(\.colorScheme) private var colorScheme
    /// The screen's height, safe area included: the full player's compact height stops at
    /// 55% of it (requests-10 decision 65).
    @State private var screenHeight: CGFloat = 0
    @State private var screenWidth: CGFloat = 0
    @State private var bottomSafeArea: CGFloat = 0
    /// The mini player's tap grows the player's panel out of the accessory to the large
    /// height, where the sheet takes its place (decision 82, as the reader bar's pull).
    @State private var miniPlayer = MiniPlayerExpansion()
    @State private var pull = PlayerPull()
    @State private var playerReveal = PlayerSheetReveal()
    @State private var pullEnding: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.selectedTab) {
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                LibraryView()
            }
            Tab("Listen", systemImage: "headphones", value: AppTab.listen) {
                ListenView()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .background {
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: ScreenMetrics.self) { proxy in
                    ScreenMetrics(
                        width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                        height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom,
                        bottomSafeArea: proxy.safeAreaInsets.bottom)
                } action: { metrics in
                    screenHeight = metrics.height
                    screenWidth = metrics.width
                    bottomSafeArea = metrics.bottomSafeArea
                }
        }
        .tabViewBottomAccessory(isEnabled: model.playing.isListened) {
            MiniPlayerView()
        }
        // The panel the mini player's tap grows, with the player laid out ahead of time,
        // over the tab bar and the accessory.
        .overlay {
            if canExpandPlayer, model.playing.isListened {
                PlayerPullPanel(pull: pull, screen: screen, reveal: playerReveal) {
                    MiniPlayerView(picture: .init(isInline: miniPlayer.isInline))
                }
            }
        }
        .environment(miniPlayer)
        .onChange(of: miniPlayer.requests) {
            expandPlayer()
        }
        .fullScreenCover(item: $model.reader) { route in
            // Another book while the cover is up (Open in Reader from the full player over
            // the reader) is a new reader, not the old one's state with another id.
            ReaderView(bookID: route.bookID)
                .id(route.bookID)
                .environment(\.systemColorScheme, colorScheme)
        }
        .sheet(isPresented: $model.isFullPlayerPresented, onDismiss: playerDismissed) {
            FullPlayerView(
                opening: .large, screenHeight: screenHeight,
                onSheetFrame: { frame in
                    if frame != nil { pullSheetShown() }
                },
                reveal: playerReveal)
        }
        .sheet(item: $model.onboarding) { screen in
            switch screen {
            case .firstRun: FirstRunView()
            case .consent: ConsentView()
            }
        }
    }

    private var screen: CGSize { CGSize(width: screenWidth, height: screenHeight) }

    /// Where the sheet has its compact height and motion is welcome: the panel grows there;
    /// elsewhere the tap presents the sheet as the system does.
    private var canExpandPlayer: Bool {
        !reduceMotion && horizontalSizeClass == .compact && verticalSizeClass != .compact
            && screenWidth > 0 && screenHeight > 0
    }

    /// The mini player was tapped: the panel comes out of the accessory, drawn there first,
    /// and goes up to the large height, where the sheet is presented with no animation; the
    /// panel goes once the sheet is on screen (`pullSheetShown`).
    private func expandPlayer() {
        // One sheet at a time: with the first-run or consent screen up the player waits, as
        // the system's presentation would.
        guard canExpandPlayer, let frame = miniPlayer.frame, model.playing.book != nil,
              !model.isFullPlayerPresented, model.onboarding == nil, !pull.isActive
        else {
            model.showFullPlayer()
            return
        }
        let geometry = PlayerPullGeometry.forPlayerSheet(
            capsule: frame, screen: screen, dynamicTypeSize: dynamicTypeSize, bottomInset: bottomSafeArea,
            dimAtLarge: PlayerPullGeometry.systemLargeDim)
        pull.expand(geometry, to: .large)
        miniPlayer.hidesContent = true
        Task {
            await DisplayFrame.next()
            guard pull.settling == .large, pull.geometry == geometry else { return }
            withAnimation(PlayerPullLook.expand, completionCriteria: .logicallyComplete) {
                pull.top = geometry.top(for: .large)
            } completion: {
                guard pull.settling == .large else { return }
                guard !model.isFullPlayerPresented, model.onboarding == nil, model.playing.book != nil else {
                    endPull()
                    return
                }
                playerReveal.isPending = true
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { model.showFullPlayer() }
            }
        }
    }

    /// The sheet's first frame after the panel presented it, hidden (`PlayerSheetReveal`): a
    /// frame on, the panel goes and the sheet shows in the same update.
    private func pullSheetShown() {
        guard pull.settling != nil else {
            playerReveal.show()
            return
        }
        guard pullEnding == nil else { return }
        pullEnding = Task {
            await DisplayFrame.next()
            endPull()
            await DisplayFrame.next()
            playerReveal.show()
            pullEnding = nil
        }
    }

    private func endPull() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pull.end()
            miniPlayer.hidesContent = false
        }
    }

    private func playerDismissed() {
        playerReveal.isPending = false
        playerReveal.show()
        if pull.isActive { endPull() }
    }
}

/// The screen's size and bottom safe area, measured together.
private nonisolated struct ScreenMetrics: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
    var bottomSafeArea: CGFloat
}
