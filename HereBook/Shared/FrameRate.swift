import QuartzCore
import UIKit

/// How fast the app draws its own frame-by-frame motion on a ProMotion display (decision 89):
/// up to 120 frames a second by default, or held to 60 by the setting in Settings → Display.
/// The app's display links ask for `range`: the scrolling text's glide and scrub, the
/// player's sheet as the layout follows it, and the next-frame waits. Each runs only while
/// something moves, so with nothing moving the display drops to its lowest rate on its own.
/// (Info.plist's `CADisableMinimumFrameDurationOnPhone` lets an iPhone go past 60 at all.)
enum FrameRate {
    /// Where the setting is kept (`@AppStorage`); absent means on.
    static let key = "display.highFrameRate"

    /// Whether the app may draw past 60 frames a second.
    static var allowsHighRate: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// The most frames a second the app draws, on a display that can show `maximum`.
    static func maximum(onDisplayOf maximum: Int) -> Int {
        allowsHighRate ? max(maximum, 1) : min(max(maximum, 1), 60)
    }

    /// What the app's display links ask for: up to 120 a second, or 60 with the setting off.
    static var range: CAFrameRateRange {
        allowsHighRate
            ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            : CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    }

    /// Whether this device's display can show more than 60 frames a second (the setting
    /// shows only there).
    @MainActor static var isAvailable: Bool {
        (AppWindow.current?.windowScene?.screen.maximumFramesPerSecond ?? 60) > 60
    }

    /// One frame at the most the app draws a second on `screen` (60 a second when the
    /// screen is not known).
    @MainActor static func frameDuration(on screen: UIScreen?) -> CFTimeInterval {
        1 / Double(maximum(onDisplayOf: screen?.maximumFramesPerSecond ?? 60))
    }

    /// One frame at the most the app draws a second on the app's window's screen.
    @MainActor static var frameDuration: CFTimeInterval {
        frameDuration(on: AppWindow.current?.windowScene?.screen)
    }
}
