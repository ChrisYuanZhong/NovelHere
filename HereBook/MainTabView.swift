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
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                } action: { height in
                    screenHeight = height
                }
        }
        .tabViewBottomAccessory(isEnabled: model.playing.isListened) {
            MiniPlayerView()
        }
        .fullScreenCover(item: $model.reader) { route in
            // Another book while the cover is up (Open in Reader from the full player over
            // the reader) is a new reader, not the old one's state with another id.
            ReaderView(bookID: route.bookID)
                .id(route.bookID)
                .environment(\.systemColorScheme, colorScheme)
        }
        .sheet(isPresented: $model.isFullPlayerPresented) {
            FullPlayerView(opening: .large, screenHeight: screenHeight)
        }
        .sheet(item: $model.onboarding) { screen in
            switch screen {
            case .firstRun: FirstRunView()
            case .consent: ConsentView()
            }
        }
    }
}
