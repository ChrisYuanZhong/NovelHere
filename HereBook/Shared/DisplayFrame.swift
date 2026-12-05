import QuartzCore
import UIKit

/// The next frame on screen. A tap's expansion puts the panel where the source is, then
/// animates it from there: an animation begun before that frame was drawn would start from
/// where the panel last was (the screen's top).
@MainActor
enum DisplayFrame {
    static func next() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DisplayFrameTick(continuation).start()
        }
    }
}

@MainActor
private final class DisplayFrameTick: NSObject {
    private var continuation: CheckedContinuation<Void, Never>?
    private var link: CADisplayLink?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func start() {
        // The link keeps its target (this) until it is invalidated at the tick.
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = FrameRate.range
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        link?.invalidate()
        link = nil
        continuation?.resume()
        continuation = nil
    }
}
