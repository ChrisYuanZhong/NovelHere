import OSLog
import SwiftUI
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

/// The status bar's place at the window's top, whether the status bar shows or not (PLAN 4.5:
/// it shows and hides with the reader's bars). On an iPad, and an iPhone with a Home button,
/// the window's safe area takes the status bar in only while it shows, so text laid out inside
/// the safe area moved, and was laid out again, as the bars came and went. The most the safe
/// area's top has been at a window size is that size's status bar's place: it is seen in the
/// library, which always shows the status bar, and in the reader while its bars show. An
/// iPhone with the Dynamic Island has it in the safe area either way, and an iPhone in
/// landscape has no status bar (a size of its own). Pure.
struct StatusBarPlace {
    /// A window resized freely (an iPad's windows) starts the memory again past this many sizes.
    static let maximumSizes = 16

    private struct Size: Hashable {
        let width: Int
        let height: Int

        init(_ size: CGSize) {
            width = Int(size.width.rounded())
            height = Int(size.height.rounded())
        }
    }

    private var tops: [Size: CGFloat] = [:]

    /// The window's safe area seen at `size`, the status bar showing or not. A window that
    /// fills an iPad's screen (`fillsIPadScreen`) gives the screen turned the same place: an
    /// iPad's status bar is as tall in either orientation, and a rotation with the reader's
    /// bars hidden (the Full Screen Apps setting keeps the window filling the screen) would
    /// otherwise meet a size first seen without it. Never on an iPhone, whose status bar goes
    /// in landscape.
    mutating func note(_ safeArea: UIEdgeInsets, size: CGSize, fillsIPadScreen: Bool = false) {
        // The turned size first: a memory started again keeps the size the window has.
        if fillsIPadScreen { note(top: safeArea.top, at: Size(CGSize(width: size.height, height: size.width))) }
        note(top: safeArea.top, at: Size(size))
    }

    private mutating func note(top: CGFloat, at key: Size) {
        guard top > tops[key] ?? 0 else { return }
        if tops[key] == nil, tops.count >= Self.maximumSizes { tops = [:] }
        tops[key] = top
    }

    /// The safe area at `size` with its top at the status bar's place, shown or not.
    func insets(_ safeArea: UIEdgeInsets, size: CGSize) -> UIEdgeInsets {
        var insets = safeArea
        insets.top = max(safeArea.top, tops[Size(size)] ?? 0)
        return insets
    }
}

@MainActor
extension StatusBarPlace {
    private static var shared = StatusBarPlace()

    /// Notes the window's safe area as it is now.
    static func note(_ window: UIWindow) {
        guard !window.bounds.isEmpty else { return }
        let size = window.bounds.size
        shared.note(window.safeAreaInsets, size: size, fillsIPadScreen: fillsIPadScreen(window, size: size))
    }

    /// The window is an iPad's and fills its screen (the screen's bounds follow the
    /// interface's orientation; either way round counts).
    private static func fillsIPadScreen(_ window: UIWindow, size: CGSize) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad, let screen = window.windowScene?.screen.bounds.size else {
            return false
        }
        let turned = CGSize(width: screen.height, height: screen.width)
        return Size(size) == Size(screen) || Size(size) == Size(turned)
    }

    /// The window's safe area with its top at the status bar's place, shown or not (noted
    /// first): what the reader's text stays inside, so the bars never move it.
    static func insets(of window: UIWindow) -> UIEdgeInsets {
        note(window)
        return shared.insets(window.safeAreaInsets, size: window.bounds.size)
    }

    /// Notes the window's safe area wherever it is placed, at every change: the library's root
    /// has one, so the place is known before the reader first opens at that size.
    struct Recorder: UIViewRepresentable {
        func makeUIView(context: Context) -> RecorderView { RecorderView() }
        func updateUIView(_ view: RecorderView, context: Context) {}
    }

    final class RecorderView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("RecorderView is not decoded from archives")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { StatusBarPlace.note(window) }
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            if let window { StatusBarPlace.note(window) }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let window { StatusBarPlace.note(window) }
        }
    }
}

/// The display's corners' radius, read once from a view concentric with the window.
@MainActor
enum DisplayCorner {
    private static var known: CGFloat?
    #if DEBUG
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Player")
    #endif

    static var radius: CGFloat? {
        if let known { return known }
        // A square display reads 0, an answer too; no window yet is none. Before iOS 26
        // there is no concentric corner to read: none (callers estimate it).
        guard #available(iOS 26, *), let window = AppWindow.current else { return nil }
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
