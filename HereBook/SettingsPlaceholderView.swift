import SwiftUI

struct SettingsPlaceholderView: View {
    let screen: SettingsScreen

    var body: some View {
        ContentUnavailableView {
            Label("Coming Soon", systemImage: screen.systemImage)
        } description: {
            Text("This screen is not built yet.")
        }
        .navigationTitle(Text(screen.title))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        SettingsPlaceholderView(screen: .voiceConfigurations)
    }
}
