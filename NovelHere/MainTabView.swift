import ListeningCoordinator
import SwiftUI

/// The root once launched (PLAN 10): 书架 / 听书 / 设置, the tab bar staying full size on
/// scroll (decision 111), the mini player above it while the open book is listened to (decision 68), and everything
/// the root presents: the
/// reader as a full-screen cover (told the system's light or dark, since it sets its page's),
/// the full player as a sheet (opening large, as before requests-10), and the first-run and
/// consent screens. (A failed book import is the library's alert: every import goes through
/// `AppModel.bookImporter`.)
struct MainTabView: View {
    @Environment(AppModel.self) private var model
    /// The system's scheme, read here outside the reader's cover, which sets its own.
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    /// The screen's height, safe area included: the full player's compact height stops at
    /// 55% of it (requests-10 decision 65).
    @State private var screenHeight: CGFloat = 0
    @State private var screenWidth: CGFloat = 0
    @State private var bottomSafeArea: CGFloat = 0
    /// The mini player's tap grows the player's panel out of the accessory to the large
    /// height, where the sheet takes its place (decision 82, as the reader bar's pull).
    @State private var miniPlayer: MiniPlayerExpansion
    /// The hand-offs between the panel and the sheet (`PlayerSheetHandOff`), the panel's pull
    /// the mini player's.
    @State private var handOff: PlayerSheetHandOff
    /// The height the player's sheet opens at: large, but where a swipe up on the mini player
    /// was let go at compact.
    @State private var playerOpening = PlayerDetent.large
    private var pull: PlayerPull { handOff.pull }
    private var playerReveal: PlayerSheetReveal { handOff.reveal }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init() {
        let miniPlayer = MiniPlayerExpansion()
        _miniPlayer = State(initialValue: miniPlayer)
        _handOff = State(initialValue: PlayerSheetHandOff(pull: miniPlayer.pull))
    }

    var body: some View {
        @Bindable var model = model
        // Read here, not first in the sheet's content, which would then open at the value of
        // the update before.
        let playerOpening = playerOpening
        TabView(selection: $model.selectedTab) {
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                LibraryView()
                    .miniPlayerBar()
            }
            Tab("Listen", systemImage: "headphones", value: AppTab.listen) {
                ListenView()
                    .miniPlayerBar()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
                    .miniPlayerBar()
            }
        }
        // The tab bar never folds into its minimized pill on a scroll (decision 111).
        .tabBarNeverMinimizes()
        .modifier(ReaderReviewRequest())
        // The status bar shows here: its place is known before the reader opens at this size,
        // where the text keeps it with the bars hidden too (`StatusBarPlace`).
        .background { StatusBarPlace.Recorder().ignoresSafeArea().accessibilityHidden(true) }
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
        .miniPlayerAccessory(isEnabled: model.playing.isListened) {
            // Hosted by the tab bar, outside this view's tree, as a presentation is.
            if #available(iOS 26.1, *) {
                AccessoryMiniPlayer()
                    .withAppEnvironment(model, miniPlayer: miniPlayer)
            }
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
        // While a pull shows, the hand-off answers (`PlayerSheetHandOff.playerAsked`).
        .onChange(of: miniPlayer.requests) {
            handOff.playerAsked { expandPlayer() }
        }
        .onChange(of: miniPlayer.cardRequests) {
            handOff.playerAsked { model.showFullPlayer() }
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
            miniPlayer.pullBegan = { top in pullBegan(top: top) }
            miniPlayer.pullLetGo = { velocity in handOff.release(velocity: velocity) }
            playerReveal.onDimmingSeen = { dimming, appearance in dimming.remember(for: appearance, in: model.defaults) }
            handOff.host = PlayerSheetHandOff.Host(
                // One sheet at a time: with the first-run or consent screen up the player
                // waits, as the system's presentation would.
                canPresent: { !model.isFullPlayerPresented && model.onboarding == nil && model.playing.book != nil },
                present: { height in
                    self.playerOpening = height
                    withoutAnimation { model.showFullPlayer() }
                },
                presentSliding: { height in
                    self.playerOpening = height
                    model.showFullPlayer()
                },
                isPresented: { model.isFullPlayerPresented },
                dismiss: { model.isFullPlayerPresented = false },
                ended: { miniPlayer.hidesContent = false })
        }
        .fullScreenCover(item: $model.reader) { route in
            // Another book while the cover is up (Open in Reader from the full player over
            // the reader, which keeps the cover: `ReaderRoute.id`) is a new reader, not the
            // old one's state with another id.
            ReaderView(bookID: route.bookID)
                // Inside the identity: for a book replaced in place too.
                .onAppear { model.readerRise?.readerCame() }
                .id(route.bookID)
                .environment(\.systemColorScheme, colorScheme)
                .withAppEnvironment(model)
        }
        .sheet(isPresented: $model.isFullPlayerPresented, onDismiss: playerDismissed) {
            FullPlayerView(
                opening: playerOpening, screenHeight: screenHeight,
                onSheetFrame: { frame in
                    handOff.sheetFrame(frame)
                    // Under a drag the panel took over, its end shows the sheet (after the
                    // hidden sheet has come to rest), not the sheet's own moves.
                    if frame != nil, !handOff.followsDrag { handOff.sheetShown() }
                },
                reveal: playerReveal,
                // Open in Reader slides the sheet away, then the reader's page rises.
                onClose: { bookID in bookID == nil && closePlayerIntoMiniPlayer() })
                // For the reader's page color (Open in Reader).
                .environment(\.systemColorScheme, colorScheme)
                .withAppEnvironment(model)
        }
        .sheet(item: $model.onboarding) { screen in
            Group {
                switch screen {
                case .firstRun: FirstRunView()
                case .consent: ConsentView()
                }
            }
            .withAppEnvironment(model)
        }
    }

    private var screen: CGSize { CGSize(width: screenWidth, height: screenHeight) }

    /// Where the sheet has its compact height and motion is welcome: the panel grows there;
    /// elsewhere the tap presents the sheet as the system does. An iPhone in portrait and an
    /// iPad window at regular width from iPadOS 26 (`PlayerPullGeometry.isAvailable`): an iPad
    /// window at compact width was never measured.
    private var canExpandPlayer: Bool {
        !reduceMotion && PlayerPullGeometry.isAvailable(
            horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
            && screenWidth > 0 && screenHeight > 0
    }

    /// The mini player was tapped, with no pull showing (`PlayerSheetHandOff.playerAsked`): the
    /// panel comes out of the accessory, drawn there first, and goes up to the large height,
    /// where the sheet takes its place. One that waited for a close asks nothing once the mini
    /// player has gone (a Stop meanwhile).
    private func expandPlayer() {
        // A pull showing is the hand-off's to answer, never with a second sheet over it.
        guard model.playing.isListened, !pull.isActive else { return }
        // One sheet at a time: with the first-run or consent screen up the player waits, as
        // the system's presentation would.
        guard canExpandPlayer, let frame = miniPlayer.frame, model.playing.book != nil,
              !model.isFullPlayerPresented, model.onboarding == nil
        else {
            model.showFullPlayer()
            return
        }
        handOff.expand(geometry(miniPlayer: frame), to: .large)
    }

    /// A swipe up began on the mini player: the panel comes out of the accessory with its top
    /// at `top`, under the finger. Where the tap grows no panel, the swipe shows the player as
    /// the tap does, and there is nothing to pull (false); nor while a pull let go is still
    /// settling.
    private func pullBegan(top: CGFloat) -> Bool {
        guard model.playing.isListened, !pull.isActive else { return false }
        guard canExpandPlayer, let frame = miniPlayer.frame, model.playing.book != nil,
              !model.isFullPlayerPresented, model.onboarding == nil
        else {
            model.showFullPlayer()
            return false
        }
        handOff.begin(geometry(miniPlayer: frame), top: top)
        return true
    }

    /// The panel's shapes out of the mini player at `frame`, dimming the tab view as the
    /// system does under the sheet, at both heights, with this device's dimming for the
    /// appearance (`SheetDimming`).
    private func geometry(miniPlayer frame: CGRect) -> PlayerPullGeometry {
        PlayerPullGeometry.forPlayerSheet(
            capsule: frame, screen: screen, dynamicTypeSize: dynamicTypeSize, bottomInset: bottomSafeArea,
            systemDimming: SheetDimming.current(for: dimmingAppearance, in: model.defaults), capsuleGlassStays: true)
    }

    private var dimmingAppearance: SheetDimming.Appearance {
        SheetDimming.Appearance(isDark: colorScheme == .dark, isHighContrast: colorSchemeContrast == .increased)
    }

    private var closeEnvironment: PlayerCloseEnvironment {
        PlayerCloseEnvironment(
            reduceMotion: reduceMotion, horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass, dynamicTypeSize: dynamicTypeSize,
            dimmingAppearance: dimmingAppearance)
    }

    /// The player closes (its close button, a swipe down that let it go drawn at `swiped`)
    /// back into the mini player, the tap's expansion backward (the owner's request): the
    /// panel shows where the sheet is drawn and shrinks into the accessory, whose content
    /// shows again as it lands (`PlayerSheetHandOff.close`). Only where the tap expands it;
    /// else (false) the sheet slides away.
    private func closePlayerIntoMiniPlayer(swiped: CGRect? = nil) -> Bool {
        // A swipe's dismissal has been reported already (`playerDismissed`): the sheet is
        // still on screen, sliding away.
        guard canExpandPlayer, swiped != nil || model.isFullPlayerPresented, model.playing.isListened,
              playerReveal.canCollapse, !pull.isActive, let frame = miniPlayer.frame
        else { return false }
        return handOff.close(geometry(miniPlayer: frame), swiped: swiped, sheetTop: handOff.lastFrame?.minY)
    }

    /// A finger began moving the open sheet (from `rest` to `frame`, window points): the
    /// panel takes its place under the finger and follows it, as the mini player's tap's
    /// way would be there (the owner's request: a drag of the open sheet plays the panel's
    /// way, back into the mini player or to a height). Where the tap expands the player;
    /// else (false) the system drags the sheet. At large a drag up only stretches the sheet.
    private func sheetDragBegan(_ frame: CGRect, rest: CGRect) -> Bool {
        guard canExpandPlayer, model.isFullPlayerPresented, model.playing.isListened, !pull.isActive,
              let miniFrame = miniPlayer.frame
        else { return false }
        let geometry = geometry(miniPlayer: miniFrame)
        let isLarge = rest.minY < (geometry.compactTop + geometry.largeTop) / 2
        guard !(isLarge && frame.minY < rest.minY) else { return false }
        handOff.dragBegan(geometry, frame: frame)
        return true
    }

    private func playerDismissed() {
        playerOpening = .large
        handOff.sheetGone()
    }
}

/// The screen's size and bottom safe area, measured together.
private nonisolated struct ScreenMetrics: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
    var bottomSafeArea: CGFloat
}

extension View {
    /// `tabBarMinimizeBehavior(.never)`; before iOS 26 the tab bar never minimizes.
    @ViewBuilder
    fileprivate func tabBarNeverMinimizes() -> some View {
        if #available(iOS 26, *) { tabBarMinimizeBehavior(.never) } else { self }
    }

    /// The tab view's bottom accessory (iOS 26.1, which can turn it off). Before iOS 26.1 each
    /// tab shows the mini player as a bar of its own (`miniPlayerBar`).
    @ViewBuilder
    fileprivate func miniPlayerAccessory<Content: View>(
        isEnabled: Bool, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled, content: content)
        } else {
            self
        }
    }

    /// Before iOS 26.1: the mini player as a bar above the tab bar while the open book is
    /// listened to, in place of the tab view's bottom accessory.
    @ViewBuilder
    fileprivate func miniPlayerBar() -> some View {
        if #available(iOS 26.1, *) { self } else { modifier(MiniPlayerBar()) }
    }
}

/// The mini player above the tab bar before iOS 26.1.
private struct MiniPlayerBar: ViewModifier {
    @Environment(AppModel.self) private var model
    /// About the bottom accessory's height above the tab bar.
    private static let height: CGFloat = 56

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if model.playing.isListened {
                // It fills the accessory's height (`MiniPlayerView`), so the bar sets one.
                MiniPlayerView()
                    .frame(height: Self.height)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
        }
    }
}
