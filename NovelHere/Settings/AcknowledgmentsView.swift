import SwiftUI

/// 致谢 (PLAN 14): the open-source libraries NovelHere is built with (and the notices GRDB
/// carries in its own sources), the projects whose MOBI format descriptions its reader
/// follows, and their licenses.
struct AcknowledgmentsView: View {
    var body: some View {
        List {
            Section {
                Text("NovelHere is built with these open-source libraries, used under the licenses below.", comment: "Acknowledgments: above GRDB.swift (with the Rails and Swift notices in its sources) and ZIPFoundation, each followed by its license text.")
            }
            licenses(of: .library)
            Section {
                Text("NovelHere's MOBI and AZW3 reader follows the format descriptions in these MIT-licensed projects.", comment: "Acknowledgments: above xo/magic and kindling, whose descriptions of the MOBI format the reader follows; none of their code is in the app.")
            }
            licenses(of: .formatDescription)
        }
        .readableWidth()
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
