import CoreModel
import SwiftUI

/// The paged reader in SwiftUI (the slide, curl and none page turns). The reader model
/// drives it directly (`ReaderSurface`); the view only hands it the page turn in effect.
struct PagedReaderView: UIViewControllerRepresentable {
    let reader: ReaderModel
    /// Slide, curl or none (curl turns into slide under Reduce Motion).
    let turn: PageTurn

    func makeUIViewController(context: Context) -> PagedReaderController {
        let controller = PagedReaderController(reader: reader, turn: turn)
        reader.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: PagedReaderController, context: Context) {
        controller.setTurn(turn)
    }
}
