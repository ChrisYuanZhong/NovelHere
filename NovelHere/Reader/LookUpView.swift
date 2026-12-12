import SwiftUI
import UIKit

/// Text to look up (查询), presented by the reader in a sheet of its own.
struct LookUpTerm: Identifiable {
    let id = UUID()
    let text: String
}

/// The system's dictionary for a selection (PLAN 4.5 查询): `UIReferenceLibraryViewController`,
/// which brings its own bar and Done button and offers to download dictionaries.
struct LookUpView: UIViewControllerRepresentable {
    let term: LookUpTerm

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term.text)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
