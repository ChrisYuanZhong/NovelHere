import SwiftUI
import UIKit

/// The player sheet's own background (decision 82, revised): the system background raised, as
/// a sheet's is, opaque, coming in as the layout goes from compact (the system's glass alone)
/// to large (`travel`).
///
/// The system's large sheet is its glass turned opaque, and over the reader's full-screen
/// cover it came out dark green (25, 33, 23 over the dark page; 37, 37, 40 over the library),
/// a known iOS 26 and later issue (FB23093425, no workaround from Apple); the system's
/// dimming there was green too. So the player paints this itself, and the pull's panel paints
/// the same, and the two meet with no step in color where the sheet takes the panel's place.
enum PlayerSheetBackground {
    static let color = Color(uiColor: UIColor { traits in
        UIColor.systemBackground.resolvedColor(with: traits.modifyingTraits { $0.userInterfaceLevel = .elevated })
    })
}
