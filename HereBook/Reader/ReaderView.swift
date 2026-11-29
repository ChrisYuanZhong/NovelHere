import SwiftUI

/// The reader, presented full screen by the root (PLAN 4.5, 10). Its state lives in a
/// `ReaderModel` made once per presentation; `ReaderPage` is the screen.
struct ReaderView: View {
    let bookID: String
    @Environment(AppModel.self) private var model

    var body: some View {
        ReaderPage(reader: ReaderModel(bookID: bookID, app: model))
    }
}
