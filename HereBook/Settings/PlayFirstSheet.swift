import SwiftUI

/// Play First on its own (plan §1 additions): the notice's "Play First" button and the
/// status line's accessibility action open it over the player, 听书 or the reader, so the
/// setting is changed where the notice was read, without a trip through Settings.
struct PlayFirstSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                PlayFirstSection(showsHeader: false)
            }
            .navigationTitle("Play First")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
