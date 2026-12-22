import SwiftUI

enum ReaderTutorialStep: String {
    case navigate, contents, player, finished

    static let first = Self.navigate

    var next: Self {
        switch self {
        case .navigate: .contents
        case .contents: .player
        case .player, .finished: .finished
        }
    }

    var instruction: LocalizedStringKey {
        switch self {
        case .contents: "Tap the chapter title to open the table of contents."
        case .navigate: "Swipe left or right here to move through the chapter."
        case .player: "Swipe up here to open the player."
        case .finished: ""
        }
    }
}

struct ReaderTutorial: View {
    let step: ReaderTutorialStep
    let target: CGRect?
    let advance: (ReaderTutorialStep) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let target = self.target ?? .zero
            let visible = !target.isEmpty && frame.intersects(target)
            ZStack {
                if visible {
                    let hole = target.offsetBy(dx: -frame.minX, dy: -frame.minY)
                    spotlight(hole, in: proxy.size)
                        .id(reduceMotion ? step : .contents)
                        .transition(.opacity)

                    let below = hole.midY < proxy.size.height / 2
                    card
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: below ? .top : .bottom)
                        .padding(.horizontal)
                        .padding(below ? .top : .bottom, (below ? hole.maxY : proxy.size.height - hole.minY) + 12)
                        .id(reduceMotion ? step : .contents)
                        .transition(reduceMotion ? .opacity :
                            .scale(scale: 0.92, anchor: below ? .top : .bottom).combined(with: .opacity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            // Next keeps the card and spotlight in place in the view hierarchy. A real
            // gesture removes them, leaving the old step intact as it fades away.
            .animation(.easeInOut(duration: 0.26), value: visible)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.42), value: step)
        }
        .ignoresSafeArea()
    }

    private func spotlight(_ hole: CGRect, in size: CGSize) -> some View {
        let outside = Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: hole.height / 2, height: hole.height / 2))
        }
        return ZStack {
            Color.black.opacity(0.65)
            // Feather the shade around the capsule, then cut out its exact bounds.
            // The clear center and the touch target never depend on the blur.
            Capsule()
                .frame(width: hole.width + 2 * hole.height, height: 3 * hole.height)
                .blur(radius: hole.height)
                .blendMode(.destinationOut)
                .position(x: hole.midX, y: hole.midY)
            Capsule()
                .frame(width: hole.width, height: hole.height)
                .blendMode(.destinationOut)
                .position(x: hole.midX, y: hole.midY)
            Capsule()
                .stroke(.white, lineWidth: 2)
                .frame(width: hole.width, height: hole.height)
                .position(x: hole.midX, y: hole.midY)
        }
        .compositingGroup()
        .contentShape(outside, eoFill: true)
        .onTapGesture {}
        .accessibilityHidden(true)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(step.instruction)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .id(step)
                .transition(.opacity)
            HStack {
                Button("Skip Tutorial") { advance(.finished) }
                    .background { touchArea { advance(.finished) } }
                Spacer()
                Button(step.next == .finished ? LocalizedStringKey("Done") : LocalizedStringKey("Next")) {
                    advance(step.next)
                }
                .buttonStyle(.borderedProminent)
                .contentTransition(.opacity)
                .background { touchArea { advance(step.next) } }
            }
            .font(.subheadline)
        }
        .padding()
        .frame(maxWidth: 320)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }

    /// Behind a button drawn less than 44 points tall: a tap that far around it takes it all
    /// the same, with the card laid out as before.
    private func touchArea(_ action: @escaping () -> Void) -> some View {
        Color.clear
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            .onTapGesture(perform: action)
            .accessibilityHidden(true)
    }
}
