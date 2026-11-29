import Foundation

// "Open in HereBook" from Files, the share sheet or AirDrop (`.onOpenURL`, PLAN 2).
extension AppModel {
    /// Imports the file through the library's importer (`bookImporter`: progress, the
    /// encoding question of a TXT file, a duplicate opening the book, failures in an alert)
    /// and shows the library, where those appear: the reader and the full player close. A
    /// copy the system put in the app's Inbox (Info.plist: not opened in place) is removed
    /// afterwards, as the library keeps a copy of its own. Before the launch has finished the
    /// file waits for it. Returns once the file is done (or held for its encoding).
    func importBook(at url: URL) async {
        guard url.isFileURL else { return }
        guard launchedServices != nil else {
            pendingImports.append(url)
            return
        }
        reader = nil
        isFullPlayerPresented = false
        selectedTab = .library
        await bookImporter.importFiles([url], into: self, removingAfterwards: Self.isInboxCopy(url))
    }

    /// The file is one the system copied into Documents/Inbox for the app.
    private static func isInboxCopy(_ url: URL) -> Bool {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return false }
        // Resolved, as the system may hand the file over under /private/var and Foundation
        // name the directory under /var.
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath().path + "/"
        return url.resolvingSymlinksInPath().path.hasPrefix(inbox)
    }
}
