import SwiftUI

/// Play First on its own (plan §1 additions): the notice's "Play First" button and the
/// status line's accessibility action open it over the player, 听书 or the reader, so the
/// order is changed where the notice was read, without a trip through Settings
/// (requests-6 decision 51: `PlayFirstView`).
struct PlayFirstSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PlayFirstView()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        // Esc on a hardware keyboard closes this sheet, not the player or
                        // the reader under it.
                        Button("Done") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
