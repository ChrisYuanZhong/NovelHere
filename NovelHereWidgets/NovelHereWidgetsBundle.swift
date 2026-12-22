import SwiftUI
import WidgetKit

/// The book's own controls outside the app (decision 151).
@main
struct NovelHereWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ListeningActivityWidget()
        BookPlayPauseControl()
    }
}
