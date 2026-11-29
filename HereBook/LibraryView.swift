import SwiftUI

struct LibraryView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("No Books Yet", systemImage: "books.vertical")
            } description: {
                Text("Import a book from Files to start reading and listening.")
            } actions: {
                Button("Import") {
                    // Book import arrives with the library milestone.
                }
                .buttonStyle(.borderedProminent)
            }
            .navigationTitle("Library")
        }
    }
}

#Preview {
    LibraryView()
}
