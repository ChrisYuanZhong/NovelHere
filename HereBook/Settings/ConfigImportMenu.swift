import SwiftUI

/// The two ways to import a cloud config (PLAN 5.1: paste JSON, or pick a `.json` file), as
/// one menu for the config list's toolbar and the first-run screen.
struct ConfigImportMenu<MenuLabel: View>: View {
    let pickFile: () -> Void
    let paste: () -> Void
    @ViewBuilder let label: () -> MenuLabel

    var body: some View {
        Menu {
            Button("From a File…", systemImage: "doc", action: pickFile)
            Button("Paste JSON…", systemImage: "doc.on.clipboard", action: paste)
        } label: {
            label()
        }
    }
}
