import QuartzCore
import UIKit

/// How fast the app draws its own frame-by-frame motion (decision 89): up to 120 frames a
/// second on a ProMotion display, as the system's own scrolling and animations always do.
/// The app's display links ask for `range`: the scrolling text's glide and scrub, the
/// player's sheet as the layout follows it, and the next-frame waits. Each runs only while
/// something moves, so with nothing moving the display drops to its lowest rate on its own.
/// (Info.plist's `CADisableMinimumFrameDurationOnPhone` lets an iPhone's links go past 60.)
enum FrameRate {
    /// What the app's display links ask for.
    static let range = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)

    /// One frame at the most `screen` shows a second (60 a second when it is not known).
    @MainActor static func frameDuration(on screen: UIScreen?) -> CFTimeInterval {
        1 / Double(max(screen?.maximumFramesPerSecond ?? 60, 1))
    }

    /// One frame at the most the app's window's screen shows a second.
    @MainActor static var frameDuration: CFTimeInterval {
        frameDuration(on: AppWindow.current?.windowScene?.screen)
    }
}
