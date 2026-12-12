import CoreModel
import Foundation
import Listening
import ReaderFonts
import SwiftUI

/// Whether the reader's font can be used now (design-2 §5.3): a family that is gone shows
/// a word beside its name, while the page falls back to the system font.
enum ReaderFontAvailability: Equatable {
    case available
    /// One of Apple's fonts, not on the device (purged, or never downloaded here): the
    /// catalog's, or one a download of the catalog's brings (STKaiti, decision 79).
    case notDownloaded
    /// Any other family the system no longer has.
    case unavailable
}

// Apple's downloadable Chinese fonts (design-2 §5.4).
extension AppModel {
    /// Downloads one of Apple's fonts on the user's tap, then chooses it, unless the reader's
    /// font was changed meanwhile; the page is set again in it either way. A family outside
    /// the catalog (the reader's STKaiti, gone) downloads through the catalog family whose
    /// download brings it (Kaiti SC), and stays the reader's font (decision 79).
    func downloadFont(_ family: String) {
        let fontAtTap = readerAppearance.font
        let download = AppleChineseFonts.catalogFamily(for: family) ?? family
        Task {
            guard await fontDownloads.download(download), fontDownloads.isUsable(family) else { return }
            // The row's Cancel Download ring goes, away from VoiceOver's focus.
            let name = ReaderFontName.of(.family(family), imported: [])
            AccessibilityNotification.Announcement(String(
                localized: "Downloaded the font “\(name)”",
                comment: "VoiceOver announcement when one of Apple's fonts finished downloading; the font's name.")).post()
            fontGeneration += 1
            guard readerAppearance.font == fontAtTap, readerAppearance.font != .family(family) else { return }
            var appearance = readerAppearance
            appearance.font = .family(family)
            setReaderAppearance(appearance)
        }
    }

    /// Right after the facade launched, before the first screen is drawn (decision 79): the
    /// Apple fonts NovelHere made usable on this device before are matched again, off the main
    /// actor and one at a time, the reader's font as the last process left it first
    /// (`FontDownloader.activateRemembered`); each match goes to the diagnostics log.
    func activateRememberedFonts(_ services: NovelHereServices) {
        fontDownloads.record = { services.recordFont($0) }
        fontDownloads.activateRemembered()
    }

    /// At launch (decision 79), once the stored appearance is read: the stored font's
    /// family, whatever it is, is matched so this process can use it (on the device: no
    /// network and no UI; purged: downloaded again on whatever network there is, shown in the
    /// font list, decision 34), ahead of the remembered ones still queued. The page is set
    /// again once it matches; until then it shows the system font. Then the rest of Apple's
    /// catalog is probed with the download refused (`FontDownloader.probeCatalog`), so fonts
    /// already on the device show as available with no tap.
    func activateReaderFont(_ services: NovelHereServices) async {
        let family: String? =
            if case .family(let family)? = await services.currentReaderAppearance()?.font { family } else { nil }
        if await fontDownloads.activateReaderFont(family) { fontGeneration += 1 }
        fontDownloads.probeCatalog()
    }

    /// Whether the font can be used now. A family being activated at launch counts as
    /// available, so the word does not flash.
    func availability(of font: ReaderFont) -> ReaderFontAvailability {
        guard case .family(let family) = font else { return .available }
        return fontDownloads.availability(of: family)
    }
}
