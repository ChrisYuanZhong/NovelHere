import SwiftUI

/// 致谢 (PLAN 14): the open-source libraries HereBook is built with, and their licences.
struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section {
                Text("HereBook is built with these open-source libraries, used under the MIT License.")
            }
            ForEach(Acknowledgement.all) { library in
                Section(library.name) {
                    Text(verbatim: library.licence)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }
}
