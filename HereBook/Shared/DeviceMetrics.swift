import OSLog
import UIKit

/// The app's window now: the foreground scene's key window (nil before one shows).
@MainActor
enum AppWindow {
    static var current: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let window = scene?.keyWindow, !window.bounds.isEmpty else { return nil }
        return window
    }
}

/// The window's safe area now: the status bar's band above and the home indicator's below,
/// which the sheet's shapes follow before the real sheet has been seen.
@MainActor
enum WindowSafeArea {
    static var insets: UIEdgeInsets? { AppWindow.current?.safeAreaInsets }
}

/// The display's corners' radius, read once from a view concentric with the window.
@MainActor
enum DisplayCorner {
    private static var known: CGFloat?
    #if DEBUG
    private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Player")
    #endif

    static var radius: CGFloat? {
        if let known { return known }
        // A square display reads 0, an answer too; no window yet is none.
        guard let window = AppWindow.current else { return nil }
        let probe = UIView(frame: window.bounds)
        probe.isUserInteractionEnabled = false
        probe.cornerConfiguration = .corners(radius: .containerConcentric())
        window.addSubview(probe)
        defer { probe.removeFromSuperview() }
        // The concentric radius resolves against the window once the probe is laid out in it.
        probe.layoutIfNeeded()
        let radius = max(probe.effectiveRadius(corner: .bottomLeft), 0)
        #if DEBUG
        // (The window's own `effectiveRadius` reads 0: only a concentric view answers.)
        logger.debug("Display corner radius: \(radius, privacy: .public)")
        #endif
        // A display with a home indicator has rounded corners: 0 there is a read the window
        // could not answer yet (the first expand after a launch on an iPhone 15 Pro drew the
        // panel's bottom corners square), not an answer to keep.
        if radius == 0, window.safeAreaInsets.bottom > 0 { return nil }
        known = radius
        return radius
    }
}
