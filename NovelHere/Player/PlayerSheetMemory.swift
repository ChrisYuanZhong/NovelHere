import SwiftUI
import UIKit

/// What the real player sheet taught this device, kept across launches in the app's defaults,
/// as the system's dimming is (`SheetDimming`): its shape and its large corners
/// (`FloatingSheet`), and its top bar and compact column at each text size
/// (`PlayerSheetHeight`), for each window size. So the pull's panel starts from a first guess
/// only once after an install or a system update: a sheet kept from another system version
/// may be drawn otherwise there, and none of it is taken. What is read live in a process
/// always replaces what was kept, and nothing kept that is not a finite, positive length is
/// used.
struct PlayerSheetMemory: Codable, Equatable {
    struct Screen: Codable, Equatable {
        var sheet: FloatingSheet?
        var largeCornerRadius: CGFloat?
        /// By text size (`textSizeKey`).
        var bars: [String: CGFloat] = [:]
        var columns: [String: CGFloat] = [:]
    }

    /// The system's version these were seen on.
    var system: String
    var screens: [String: Screen] = [:]

    /// A window resized freely (an iPad's windows) starts the memory again past this many
    /// sizes, as `StatusBarPlace`'s.
    static let maximumScreens = 16

    private static let key = "playerSheet.learned"

    static var currentSystem: String { UIDevice.current.systemVersion }

    static func textSizeKey(_ size: DynamicTypeSize) -> String { String(describing: size) }

    private static func screenKey(_ size: CGSize) -> String {
        "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
    }

    /// What was kept for a window of `size` on this system; nil with nothing kept.
    static func remembered(
        for size: CGSize, in defaults: UserDefaults, system: String = currentSystem
    ) -> Screen? {
        all(in: defaults, system: system).screens[screenKey(size)]
    }

    private static func all(in defaults: UserDefaults, system: String) -> PlayerSheetMemory {
        guard let data = defaults.data(forKey: key),
              let kept = try? JSONDecoder().decode(PlayerSheetMemory.self, from: data), kept.system == system
        else { return PlayerSheetMemory(system: system) }
        return kept
    }

    /// Keeps what `change` sets for a window of `size`.
    static func remember(
        for size: CGSize, in defaults: UserDefaults, system: String = currentSystem, _ change: (inout Screen) -> Void
    ) {
        guard size.width > 0, size.height > 0 else { return }
        var memory = all(in: defaults, system: system)
        let key = screenKey(size)
        let before = memory.screens[key]
        var screen = before ?? Screen()
        change(&screen)
        guard screen != before else { return }
        if before == nil, memory.screens.count >= maximumScreens { memory.screens = [:] }
        memory.screens[key] = screen
        guard let data = try? JSONEncoder().encode(memory) else { return }
        defaults.set(data, forKey: Self.key)
    }

    /// The window sizes taken from the defaults already in this process (`restore`).
    private static var restored: Set<String> = []

    /// Takes what an earlier launch kept for a window of `size`, once in a process, wherever
    /// nothing has been read live yet. Asked by the views that shape themselves from it before
    /// they do (the pull's panel, the player's sheet).
    static func restore(for size: CGSize, from defaults: UserDefaults, system: String = currentSystem) {
        guard size.width > 0, size.height > 0, restored.insert(screenKey(size)).inserted,
              let kept = remembered(for: size, in: defaults, system: system)
        else { return }
        if FloatingSheet.learned[size.height] == nil, let sheet = kept.sheet, sheet.isUsable {
            FloatingSheet.learned[size.height] = sheet
        }
        if FloatingSheet.learnedLargeCornerRadius[size.height] == nil, let radius = kept.largeCornerRadius, isLength(radius) {
            FloatingSheet.learnedLargeCornerRadius[size.height] = radius
        }
        for textSize in DynamicTypeSize.allCases {
            let key = textSizeKey(textSize)
            if PlayerSheetHeight.rememberedBar[textSize] == nil, let bar = kept.bars[key], isLength(bar) {
                PlayerSheetHeight.rememberedBar[textSize] = bar
            }
            if PlayerSheetHeight.remembered[textSize] == nil, let column = kept.columns[key], isLength(column) {
                PlayerSheetHeight.remembered[textSize] = column
            }
        }
    }

    private static func isLength(_ value: CGFloat) -> Bool { value.isFinite && value > 0 }
}
