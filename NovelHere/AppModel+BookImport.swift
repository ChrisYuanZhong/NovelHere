import Foundation

// "Open in NovelHere" from Files, the share sheet or AirDrop (`.onOpenURL`, PLAN 2).
extension AppModel {
    /// Imports the file through the library's importer (`bookImporter`: progress, the
    /// encoding question of a TXT file, a duplicate opening the book, failures in an alert)
    /// and shows the library, where those appear: the reader and the full player close.
    /// Files' Open With hands over the original in place (Info.plist:
    /// `LSSupportsOpeningDocumentsInPlace`, which Open With requires), which stays where it
    /// is; a copy the system put in the app's Inbox (the share sheet, AirDrop, Mail) is
    /// removed afterward, as the library keeps a copy of its own (and at the next launch if
    /// this one cannot: `removeStrayInboxFiles`). Before the launch has finished the file
    /// waits for it. Returns once the file is done (or held for its encoding).
    func importBook(at url: URL) async {
        guard url.isFileURL else { return }
        guard launchedServices != nil else {
            pendingImports.append(url)
            return
        }
        reader = nil
        isFullPlayerPresented = false
        selectedTab = .library
        await bookImporter.importFiles([url], into: self, removingAfterward: Self.isInboxCopy(url))
    }

    /// The file is one the system copied into Documents/Inbox for the app.
    private static func isInboxCopy(_ url: URL) -> Bool {
        guard let inbox = inboxDirectory else { return false }
        return url.resolvingSymlinksInPath().path.hasPrefix(inbox.path + "/")
    }

    /// Documents/Inbox, where the system puts the copies of "Open in" files, resolved: the
    /// system may hand a file over under /private/var and Foundation name the directory
    /// under /var.
    private static var inboxDirectory: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Inbox", isDirectory: true).resolvingSymlinksInPath()
    }

    /// Removes the Inbox copies no import holds: one whose import a kill cut short, or
    /// whose encoding question or queued import ended with the process. Documents is in the
    /// device backup, and a TXT can be tens of MB. Run at launch, before the files handed
    /// over meanwhile (`waiting`) are imported, and without suspending, so a file handed over
    /// now cannot be taken between the listing and the removal.
    func removeStrayInboxFiles(keeping waiting: [URL]) {
        guard let inbox = Self.inboxDirectory else { return }
        let held = waiting + bookImporter.heldFiles
        for url in Self.strayInboxFiles(in: inbox, keeping: held, before: Date.now.addingTimeInterval(-60)) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The files in `inbox` that are not in `keeping` and were last changed before `cutoff`
    /// (one copied in the last minute may be a file whose hand-over has not arrived yet). A
    /// copy keeps the original's content modification date, so "changed" is the attributes'
    /// change date, which the copy sets.
    static func strayInboxFiles(in inbox: URL, keeping: [URL], before cutoff: Date) -> [URL] {
        let kept = Set(keeping.map { $0.resolvingSymlinksInPath().path })
        let files = (try? FileManager.default.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: [.attributeModificationDateKey])) ?? []
        return files.filter { url in
            guard !kept.contains(url.resolvingSymlinksInPath().path) else { return false }
            let changed = (try? url.resourceValues(forKeys: [.attributeModificationDateKey]))?.attributeModificationDate
            return (changed ?? .distantPast) < cutoff
        }
    }
}
