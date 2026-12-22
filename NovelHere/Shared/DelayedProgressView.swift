import SwiftUI

/// A spinner for a wait that is usually over in a fraction of a second (a launch, a book
/// opening, a list read from the database): it comes only when the wait takes longer, not as
/// a flash each time. Its room is kept from the start, so nothing moves when it comes, and
/// VoiceOver finds it before it shows.
struct DelayedProgressView: View {
    private let title: LocalizedStringKey?
    @State private var isSlow = false

    init(_ title: LocalizedStringKey? = nil) {
        self.title = title
    }

    var body: some View {
        ZStack {
            Group {
                if let title { ProgressView(title) } else { ProgressView() }
            }
            .opacity(isSlow ? 1 : 0)
            .animation(.easeIn.delay(0.5), value: isSlow)
        }
        .onAppear { isSlow = true }
        // An element of its own: what is not drawn yet is hidden from VoiceOver.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.map { Text($0) } ?? Text("Loading"))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
