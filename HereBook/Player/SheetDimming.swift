import SwiftUI
import UIKit

/// The system's dimming under a modal sheet, as this device draws it: read from its dimming
/// view while the player sheet rests over the tab view (`PlayerSheetReveal`) and kept for each
/// appearance across launches, the panel dimming the tab view with it. Nothing in the SDK
/// gives it: until this device's has been seen, the panel takes the one measured
/// (`PlayerPullLook.systemDimming`).
struct SheetDimming: Equatable, Codable {
    var red: Double
    var green: Double
    var blue: Double
    var opacity: Double

    /// What the system sets a dimming for: each appearance and contrast has its own.
    struct Appearance: Equatable {
        var isDark: Bool
        var isHighContrast = false
    }

    init(red: Double, green: Double, blue: Double, opacity: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    /// A dimming view's color, resolved; nil for a clear one (a nonmodal sheet's).
    init?(_ color: UIColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha), alpha > 0 else { return nil }
        self.init(red: red, green: green, blue: blue, opacity: alpha)
    }

    /// Its color at full strength: the panel's dimming sets the opacity as the sheet's top goes.
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue)
    }

    /// This device's dimming for `appearance` as last seen, else the one measured.
    static func current(for appearance: Appearance, in defaults: UserDefaults) -> SheetDimming {
        remembered(for: appearance, in: defaults) ?? PlayerPullLook.systemDimming(isDark: appearance.isDark)
    }

    static func remembered(for appearance: Appearance, in defaults: UserDefaults) -> SheetDimming? {
        guard let data = defaults.data(forKey: key(for: appearance)) else { return nil }
        return try? JSONDecoder().decode(SheetDimming.self, from: data)
    }

    func remember(for appearance: Appearance, in defaults: UserDefaults) {
        guard opacity > 0, Self.remembered(for: appearance, in: defaults) != self,
              let data = try? JSONEncoder().encode(self)
        else { return }
        defaults.set(data, forKey: Self.key(for: appearance))
    }

    private static func key(for appearance: Appearance) -> String {
        "playerSheet.systemDimming." + (appearance.isDark ? "dark" : "light")
            + (appearance.isHighContrast ? ".highContrast" : "")
    }
}
