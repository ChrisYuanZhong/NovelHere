import SwiftUI

/// 致谢 (PLAN 14): the open-source libraries HereBook is built with, and their licenses.
struct AcknowledgmentsView: View {
    var body: some View {
        List {
            Section {
                Text("HereBook is built with these open-source libraries, used under the MIT License.")
            }
            ForEach(Acknowledgment.all) { library in
                Section(library.name) {
                    Text(verbatim: library.license)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Acknowledgments")
    }
}
