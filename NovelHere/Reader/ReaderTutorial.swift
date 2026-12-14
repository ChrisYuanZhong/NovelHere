import SwiftUI

enum ReaderTutorialStep: String {
    case contents, navigate, player, finished

    var next: Self {
        switch self {
        case .contents: .navigate
        case .navigate: .player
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
    @Binding var step: ReaderTutorialStep
    let target: CGRect

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            let hole = target.offsetBy(dx: -frame.minX, dy: -frame.minY)
            if !hole.isEmpty, frame.intersects(target) {
                let shade = Path { path in
                    path.addRect(CGRect(origin: .zero, size: proxy.size))
                    path.addRoundedRect(in: hole, cornerSize: CGSize(width: hole.height / 2, height: hole.height / 2))
                }
                shade.fill(.black.opacity(0.65), style: FillStyle(eoFill: true))
                    .contentShape(shade, eoFill: true)
                    .onTapGesture {}
                    .accessibilityHidden(true)
                Capsule()
                    .stroke(.white, lineWidth: 2)
                    .frame(width: hole.width, height: hole.height)
                    .position(x: hole.midX, y: hole.midY)
                    .allowsHitTesting(false)
                let below = hole.midY < proxy.size.height / 2
                card
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: below ? .top : .bottom)
                    .padding(.horizontal)
                    .padding(below ? .top : .bottom, (below ? hole.maxY : proxy.size.height - hole.minY) + 12)
            }
        }
        .ignoresSafeArea()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(step.instruction)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Skip tutorial") { step = .finished }
                Spacer()
                Button(step == .player ? LocalizedStringKey("Done") : LocalizedStringKey("Next")) {
                    step = step.next
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.subheadline)
        }
        .padding()
        .frame(maxWidth: 320)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
    }
}
