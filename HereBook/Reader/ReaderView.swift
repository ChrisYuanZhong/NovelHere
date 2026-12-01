import SwiftUI

/// The reader, presented full screen by the root (PLAN 4.5, 10). Its state lives in a
/// `ReaderModel` made once per presentation (the root gives each book its own view
/// identity); `ReaderPage` is the screen.
struct ReaderView: View {
    let bookID: String
    @Environment(AppModel.self) private var model
    /// Holds the model across evaluations of this body, which make a new view value each
    /// time: a model made in the body would be made, and dropped, at every one.
    @State private var holder = ReaderModelHolder()

    var body: some View {
        ReaderPage(reader: holder.model(bookID: bookID, app: model))
    }
}

/// The reader's model, made the first time the reader's body asks for it.
final class ReaderModelHolder {
    private var made: ReaderModel?

    func model(bookID: String, app: AppModel) -> ReaderModel {
        if let made, made.bookID == bookID { return made }
        let model = ReaderModel(bookID: bookID, app: app)
        made = model
        return model
    }
}
