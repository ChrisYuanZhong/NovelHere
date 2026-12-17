import SwiftUI

/// The scrolling reader in SwiftUI (the Scroll and Scroll (Infinite) page turns). The reader
/// model drives it directly (`ReaderSurface`); the view only hands it whether every chapter
/// is joined, which it changes in place.
struct ScrollReaderView: UIViewControllerRepresentable {
    let reader: ReaderModel
    let infinite: Bool
    let autoTurning: Bool
    /// Nil while a sheet or gesture pauses movement. Keep the chapters joined throughout.
    let autoInterval: Double?
    private var continuous: Bool { infinite || autoTurning }

    func makeUIViewController(context: Context) -> ScrollReaderController {
        let controller = ScrollReaderController(reader: reader, continuous: continuous)
        reader.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: ScrollReaderController, context: Context) {
        if continuous { controller.keepsVisibleNeighbors = !infinite }
        controller.setContinuous(continuous)
        controller.setAutoScroll(autoInterval)
    }
}
