import OSLog
import QuartzCore
import UIKit

/// The target of a display link that moves the scrolling text frame by frame (the scrub,
/// `+Scrub`; Back to Listening Position's glide, `+Scrolling`), holding the reader weakly: a
/// `CADisplayLink` retains its target, which would keep a closed reader alive until the link
/// is invalidated. A frame after the reader went invalidates the link.
final class ScrollDisplayLink: NSObject {
    private weak var controller: ScrollReaderController?
    private let tick: (ScrollReaderController, CADisplayLink) -> Void
    #if DEBUG
        private let name: String
        private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Reader")
    #endif

    /// A link on the reader's scene's display, added to the main run loop's common modes (it
    /// runs while a finger is down), at up to 120 Hz (`FrameRate.displayLink`); `name` is for
    /// the DEBUG log of its target's life.
    static func make(
        for controller: ScrollReaderController, name: String, tick: @escaping (ScrollReaderController, CADisplayLink) -> Void
    ) -> CADisplayLink {
        let target = ScrollDisplayLink(controller: controller, name: name, tick: tick)
        return FrameRate.displayLink(target: target, selector: #selector(fire), in: controller.view.window?.windowScene)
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
