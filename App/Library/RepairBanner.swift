import MarginCore
import SwiftUI

/// Library messages for a damaged library.json or notebook.json, with a Repair button (ADR-032). Nothing is repaired
/// before the person confirms. A file that can't be read right now, or that a newer Margin wrote, gets the message only.
/// Each notebook is named: "1 notebook couldn't be read" leaves people guessing which one.
struct RepairBanner: View {
    let session: AppSession
    @State private var confirmsLibrary = false
    @State private var confirmsNotebooks = false
    @State private var unreadable: [UnreadableNotebook] = []

    private var damaged: [UUID] { session.library.damagedNotebookIDs.sorted { $0.uuidString < $1.uuidString } }

    var body: some View {
        if let problem = session.library.libraryProblem {
            MBanner(kind: .warning, symbol: "exclamationmark.triangle", message: problem.message,
                    actionTitle: problem == .damaged ? "Repair…" : nil, actionIdentifier: "repairLibraryButton",
                    action: { confirmsLibrary = true })
                .confirmationDialog("Repair your folders and tags?", isPresented: $confirmsLibrary, titleVisibility: .visible) {
                    Button("Repair") { repairLibrary() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Margin rebuilds them from what it can still read and from your notebooks. Some names may be lost. Your notebooks aren't changed, and the damaged file is kept.")
                }
        }
        if let notice = session.library.unreadableNotice {
            MBanner(kind: .warning, symbol: "exclamationmark.triangle", message: ([notice] + UnreadableNotebook.names(unreadable)).joined(separator: "\n"),
                    actionTitle: damaged.isEmpty ? nil : "Repair…", actionIdentifier: "repairNotebooksButton",
                    action: { confirmsNotebooks = true })
                .confirmationDialog(notebooksTitle, isPresented: $confirmsNotebooks, titleVisibility: .visible) {
                    Button("Repair") { repairNotebooks() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text((damaged.count > 1 ? UnreadableNotebook.names(unreadable.filter(\.isRepairable)).joined(separator: "\n") + "\n\n" : "")
                         + "Margin rebuilds the notebook from its pages. Page order, sizes or the title may be lost, and deleted pages may come back. The damaged file is kept, and so are pages that can't be read.")
                }
                .onChange(of: session.library.unreadableIDs, initial: true) { unreadable = session.library.unreadableNotebooks() }
        }
    }

    private var notebooksTitle: String {
        guard damaged.count == 1 else { return "Repair \(damaged.count) notebooks?" }
        return unreadable.first { $0.id == damaged[0] }?.title.map { "Repair “\($0)”?" } ?? "Repair this notebook?"
    }

    private func repairLibrary() {
        session.perform {
            let repair = try session.library.repairLibrary()
            session.load()   // the first load stopped at the damaged file
            session.tellLibrary(repair.message)
        }
    }

    /// One that can't be repaired doesn't stop the others.
    private func repairNotebooks() {
        var repairs: [NotebookRepair] = []
        for id in damaged { session.perform { repairs.append(try session.library.repairNotebook(id)) } }
        if !repairs.isEmpty { session.tellLibrary(NotebookRepair.message(repairs)) }
    }
}

/// A page of the library with nothing on it. Not cheerful while something couldn't be read: the notes that are missing here
/// are still on the device, and an invitation to start would look as if they were gone.
struct LibraryEmpty: View {
    let library: LibraryStore
    let title: String
    let message: String
    var symbol = "book.closed"

    var body: some View {
        if library.isPartlyUnreadable {
            let repairs = library.libraryProblem == .damaged || !library.damagedNotebookIDs.isEmpty
            WSEmpty(symbol: "exclamationmark.triangle", title: "Some of your notes couldn't be read",
                    message: repairs ? "Nothing was deleted. Tap Repair… above to get them back." : "Nothing was deleted. The message above says more.")
                .accessibilityElement(children: .contain).accessibilityIdentifier("libraryUnreadable")
        } else {
            WSEmpty(symbol: symbol, title: title, message: message)
        }
    }
}
