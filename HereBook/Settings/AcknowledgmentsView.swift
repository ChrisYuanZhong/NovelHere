import SwiftUI

/// 致谢 (PLAN 14): the open-source libraries HereBook is built with, the projects whose MOBI
/// format descriptions its reader follows, and their licenses.
struct AcknowledgmentsView: View {
    var body: some View {
        List {
            Section {
                Text("HereBook is built with these open-source libraries, used under the MIT License.")
            }
            licenses(of: .library)
            Section {
                Text("HereBook's MOBI and AZW3 reader follows the format descriptions in these MIT-licensed projects.", comment: "Acknowledgments: above xo/magic and kindling, whose descriptions of the MOBI format the reader follows; none of their code is in the app.")
            }
            licenses(of: .formatDescription)
        }
        .navigationTitle("Acknowledgments")
    }

    private func licenses(of kind: Acknowledgment.Kind) -> some View {
        ForEach(Acknowledgment.all(kind)) { project in
            Section(project.name) {
                Text(verbatim: project.license)
                    .font(.footnote)
                    .textSelection(.enabled)
            }
        }
    }
}
