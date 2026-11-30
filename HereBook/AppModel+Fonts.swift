import CoreModel
import Foundation
import Listening
import ReaderFonts

/// Whether the reader's font can be used now (design-2 §5.3): a family that is gone shows
/// a word beside its name, while the page falls back to the system font.
enum ReaderFontAvailability: Equatable {
    case available
    /// One of Apple's fonts, not on the device (purged, or never downloaded here).
    case notDownloaded
    /// Any other family the system no longer has.
    case unavailable
}

// Apple's downloadable Chinese fonts (design-2 §5.4).
extension AppModel {
    /// Downloads one of Apple's fonts on the user's tap, then chooses it, unless the reader's
    /// font was changed meanwhile; the page is set again in it either way.
    func downloadFont(_ family: String) {
        let fontAtTap = readerAppearance.font
        Task {
            guard await fontDownloads.download(family) else { return }
            fontGeneration += 1
            guard readerAppearance.font == fontAtTap, readerAppearance.font != .family(family) else { return }
            var appearance = readerAppearance
            appearance.font = .family(family)
            setReaderAppearance(appearance)
        }
    }

    /// At launch: when the stored font is one of Apple's families this process cannot use
    /// yet, it is matched (on the device: no network and no UI; purged: downloaded again on
    /// whatever network there is, shown in the font list, decision 34). The page is set
    /// again once it matches; until then it shows the system font.
    func activateChosenFont(_ services: HereBookServices) async {
        var stored = services.readerAppearance().makeAsyncIterator()
        guard let appearance = await stored.next(), case .family(let family) = appearance.font,
            AppleChineseFonts.font(family: family) != nil
        else { return }
        if await fontDownloads.activate(family) { fontGeneration += 1 }
    }

    /// Whether the font can be used now. A family being activated at launch counts as
    /// available, so the word does not flash.
    func availability(of font: ReaderFont) -> ReaderFontAvailability {
        guard case .family(let family) = font else { return .available }
        if fontDownloads.state(of: family) == .onDevice || fontDownloads.activating.contains(family) { return .available }
        return AppleChineseFonts.font(family: family) == nil ? .unavailable : .notDownloaded
    }
}
