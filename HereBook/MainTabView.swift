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
    private var pull: PlayerPull { miniPlayer.pull }
    @State private var playerReveal = PlayerSheetReveal()
    @State private var pullEnding: Task<Void, Never>?
    /// The sheet's top as drawn, in window points: where a close's panel starts. Kept out of
    /// SwiftUI's state: nothing drawn reads it, and the sheet reports it at every frame it
    /// moves.
    @State private var playerSheet = PlayerSheetPlace()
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
        // A swipe down that lets the player go closes it into the mini player, as its close
        // button does (a closure made with what decides it as it is now).
        .onChange(of: closeEnvironment, initial: true) {
            playerReveal.onSwipedAway = { frame in closePlayerIntoMiniPlayer(swiped: frame) }
            // The sheet uncovers the mini player as it is swiped down: its content waits for
            // the panel to land there, as under the panel.
            playerReveal.onSwipeDismissing = { isDismissing in
                guard canExpandPlayer, !pull.isActive else { return }
                miniPlayer.hidesContent = isDismissing
            }
            playerReveal.onDragBegan = { frame, rest in sheetDragBegan(frame, rest: rest) }
            playerReveal.onDimmingSeen = { dimming, isDark in dimming.remember(isDark: isDark, in: model.defaults) }
            playerReveal.onDragMoved = { dy in pull.move(to: playerSheet.dragStart + dy) }
            playerReveal.onDragEnded = { velocity, cancelled in sheetDragEnded(velocity: velocity, cancelled: cancelled) }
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
                    playerSheet.top = frame?.minY
                    // Under a drag the panel took over, its end shows the sheet (after the
                    // hidden sheet has come to rest), not the sheet's own moves.
                    if frame != nil, !playerSheet.followsDrag { pullSheetShown() }
                },
                reveal: playerReveal,
                // Open in Reader slides the sheet away, then the reader comes up.
                onClose: { bookID in bookID == nil && closePlayerIntoMiniPlayer() })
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
    /// elsewhere the tap presents the sheet as the system does. Only on an iPhone: an iPad
    /// window in Split View or Slide Over is compact too, but its sheet was never measured.
    private var canExpandPlayer: Bool {
        !reduceMotion && PlayerPullGeometry.isAvailable(
            horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
            && screenWidth > 0 && screenHeight > 0
    }

    /// The mini player was tapped: the panel comes out of the accessory, drawn there first,
    /// and goes up to the large height, where the sheet is presented with no animation; the
    /// panel goes once the sheet is on screen (`pullSheetShown`).
    private func expandPlayer() {
        // One sheet at a time: with the first-run or consent screen up the player waits, as
        // the system's presentation would.
        guard canExpandPlayer, let frame = miniPlayer.frame, model.playing.book != nil,
              !model.isFullPlayerPresented, model.onboarding == nil, !pull.isActive,
              let geometry = geometry(miniPlayer: frame)
        else {
            model.showFullPlayer()
            return
        }
        pull.expand(geometry, to: .large)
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
                pull.limitHandOff { recoverPull() }
            }
        }
    }

    /// The panel's shapes out of the mini player at `frame`, dimming the tab view as the
    /// system does under the sheet, at both heights: with the system's dimming as drawn under
    /// the sheet now, else as last seen in this appearance; nil until it has been seen, where
    /// the system presents and dismisses the player itself (`SheetDimming`).
    private func geometry(miniPlayer frame: CGRect) -> PlayerPullGeometry? {
        let isDark = colorScheme == .dark
        let shown = playerReveal.presenterDimming.flatMap { $0.isDark == isDark ? $0.dimming : nil }
        guard let dimming = shown ?? SheetDimming.remembered(isDark: isDark, in: model.defaults) else { return nil }
        return PlayerPullGeometry.forPlayerSheet(
            capsule: frame, screen: screen, dynamicTypeSize: dynamicTypeSize, bottomInset: bottomSafeArea,
            systemDimming: dimming, capsuleGlassStays: true)
    }

    private var closeEnvironment: PlayerCloseEnvironment {
        PlayerCloseEnvironment(
            reduceMotion: reduceMotion, horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass, dynamicTypeSize: dynamicTypeSize)
    }

    /// The player closes (its close button, a swipe down that let it go drawn at `swiped`)
    /// back into the mini player, the tap's expansion backward (the owner's request): the
    /// panel shows where the sheet is drawn, the sheet goes hidden in the same update and is
    /// dismissed unseen (a swipe's dismissal goes on as the system runs it), and the panel
    /// shrinks into the accessory, whose content shows again as it lands. Only where the tap
    /// expands it; else (false) the sheet slides away.
    private func closePlayerIntoMiniPlayer(swiped: CGRect? = nil) -> Bool {
        // A swipe's dismissal has been reported already (`playerDismissed`): the sheet is
        // still on screen, sliding away.
        guard canExpandPlayer, swiped != nil || model.isFullPlayerPresented, model.playing.isListened,
              playerReveal.canCollapse, !pull.isActive, let frame = miniPlayer.frame,
              let geometry = geometry(miniPlayer: frame)
        else { return false }
        guard let start = swiped.map(geometry.swipeStart) ?? playerSheet.top.map({ (top: $0, drop: 0) }) else { return false }
        let isSwipe = swiped != nil
        pull.collapse(geometry, from: start.top, drop: start.drop)
        pull.limitHandOff { recoverPull() }
        playerReveal.closeIntoPanel()
        Task {
            // The panel has been drawn where the sheet was, where its way starts.
            await DisplayFrame.next()
            guard pull.settling == .dismiss, pull.geometry == geometry else { return }
            if !isSwipe {
                playerReveal.afterTransition {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { model.isFullPlayerPresented = false }
                }
            }
            // A swipe's speed carries on as a release's does; a tap's way starts at rest.
            withAnimation(isSwipe ? PlayerPullLook.settle : PlayerPullLook.expand, completionCriteria: .logicallyComplete) {
                pull.top = geometry.top(for: .dismiss)
                pull.drop = 0
            } completion: {
                guard pull.settling == .dismiss, pull.geometry == geometry else { return }
                endPull()
            }
        }
        return true
    }

    /// A finger began moving the open sheet (from `rest` to `frame`, window points): the
    /// panel takes its place under the finger and follows it, as the mini player's tap's
    /// way would be there (the owner's request: a drag of the open sheet plays the panel's
    /// way, back into the mini player or to a height). Where the tap expands the player;
    /// else (false) the system drags the sheet. At large a drag up only stretches the sheet.
    private func sheetDragBegan(_ frame: CGRect, rest: CGRect) -> Bool {
        guard canExpandPlayer, model.isFullPlayerPresented, model.playing.isListened, !pull.isActive,
              let miniFrame = miniPlayer.frame, let geometry = geometry(miniPlayer: miniFrame)
        else { return false }
        let isLarge = rest.minY < (geometry.compactTop + geometry.largeTop) / 2
        guard !(isLarge && frame.minY < rest.minY) else { return false }
        pull.begin(geometry, top: frame.minY)
        playerSheet.dragStart = pull.top ?? frame.minY
        playerSheet.followsDrag = true
        playerReveal.followIntoPanel()
        return true
    }

    /// The finger let the sheet's panel go: back into the mini player, the sheet dismissed
    /// unseen, as a close; or to a height, where the hidden sheet goes too and shows again
    /// once the panel and it are there.
    private func sheetDragEnded(velocity: CGFloat, cancelled: Bool) {
        guard let (target, top) = pull.release(velocity: velocity, closes: !cancelled),
              let geometry = pull.geometry
        else { return }
        pull.limitHandOff { recoverPull() }
        if target == .dismiss {
            playerReveal.closeIntoPanel()
            playerReveal.afterTransition {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { model.isFullPlayerPresented = false }
            }
        } else {
            playerReveal.setDetent?(target == .large ? .large : .compact)
        }
        withAnimation(PlayerPullLook.settle, completionCriteria: .logicallyComplete) {
            pull.top = top
        } completion: {
            guard pull.settling == target, pull.geometry == geometry else { return }
            guard target != .dismiss else {
                endPull()
                return
            }
            Task {
                await playerReveal.sheetSettled()
                guard pull.settling == target, model.isFullPlayerPresented else { return }
                endPull()
            }
        }
    }

    /// The sheet's first frame after the panel presented it, hidden (`PlayerSheetReveal`): a
    /// frame on, the panel goes and the sheet shows in the same update.
    private func pullSheetShown() {
        // Closing into the mini player: the sheet stays hidden until it is gone.
        guard pull.settling != .dismiss else { return }
        guard pull.settling != nil else {
            playerReveal.show()
            return
        }
        guard pullEnding == nil else { return }
        let target = pull.settling
        pullEnding = Task {
            await DisplayFrame.next()
            // Not while the system still presents it: its glass shown mid-way could stay
            // unseen until the sheet moved again (owner, seen once over the reader).
            await playerReveal.sheetSettled()
            guard pull.settling == target else {
                pullEnding = nil
                return
            }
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
        playerSheet.followsDrag = false
    }

    /// A hand-off that never finished (`PlayerPull.limitHandOff`): the panel goes, and a sheet
    /// still presented shows where it is; one that never came won't come hidden later.
    private func recoverPull() {
        pullEnding?.cancel()
        pullEnding = nil
        playerReveal.isPending = false
        let closes = pull.settling == .dismiss
        endPull()
        if model.isFullPlayerPresented, !closes { playerReveal.show() }
    }

    private func playerDismissed() {
        playerSheet.top = nil
        playerSheet.followsDrag = false
        playerReveal.sheetGone()
        // A close's panel goes on into the mini player.
        if pull.isActive, pull.settling != .dismiss { endPull() }
    }
}

/// Where the player sheet is, as it reports it: not observed.
private final class PlayerSheetPlace {
    var top: CGFloat?
    /// The panel's top as it took the sheet's place under a finger (`sheetDragBegan`).
    var dragStart: CGFloat = 0
    /// The panel holds the sheet's place under a drag, from its start until the pull ends.
    var followsDrag = false
}

/// The screen's size and bottom safe area, measured together.
private nonisolated struct ScreenMetrics: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
    var bottomSafeArea: CGFloat
}
