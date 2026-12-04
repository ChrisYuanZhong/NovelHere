import OSLog
import QuartzCore

/// The target of a display link that moves the scrolling text frame by frame (the scrub,
/// `+Scrub`; Back to Listening Position's glide, `+Scrolling`), holding the reader weakly: a
/// `CADisplayLink` retains its target, which would keep a closed reader alive until the link
/// is invalidated. A frame after the reader went invalidates the link.
final class ScrollDisplayLink: NSObject {
    private weak var controller: ScrollReaderController?
    private let tick: (ScrollReaderController, CADisplayLink) -> Void
    #if DEBUG
        private let name: String
        private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Reader")
    #endif

    /// A link added to the main run loop's common modes (it runs while a finger is down), at
    /// up to 120 Hz unless the setting holds the app to 60 (`FrameRate`); `name` is for the
    /// DEBUG log of its target's life.
    static func make(
        for controller: ScrollReaderController, name: String, tick: @escaping (ScrollReaderController, CADisplayLink) -> Void
    ) -> CADisplayLink {
        let target = ScrollDisplayLink(controller: controller, name: name, tick: tick)
        let link = CADisplayLink(target: target, selector: #selector(fire))
        link.preferredFrameRateRange = FrameRate.range
        link.add(to: .main, forMode: .common)
        return link
    }

    private init(controller: ScrollReaderController, name: String, tick: @escaping (ScrollReaderController, CADisplayLink) -> Void) {
        self.controller = controller
        self.tick = tick
        #if DEBUG
            self.name = name
        #endif
        super.init()
        #if DEBUG
            Self.logger.debug("\(name, privacy: .public) link proxy made (scroll)")
        #endif
    }

    isolated deinit {
        #if DEBUG
            Self.logger.debug("\(self.name, privacy: .public) link proxy released (scroll)")
        #endif
    }

    @objc private func fire(_ link: CADisplayLink) {
        guard let controller else {
            link.invalidate()
            return
        }
        tick(controller, link)
    }
}
