import MarginCore
import SwiftUI

/// One library message for a damaged library.json, damaged notebooks or both, with one Repair button (ADR-032, THE-160).
/// Nothing is repaired before the person confirms. A file that can't be read right now, or that a newer Margin wrote,
/// gets the message only. Each notebook is named: "1 notebook couldn't be read" leaves people guessing which one.
struct RepairBanner: View {
    let session: AppSession
    @State private var confirms = false
    @State private var unreadable: [UnreadableNotebook] = []

    private var library: LibraryStore { session.library }

    var body: some View {
        if library.isPartlyUnreadable {
            let offer = RepairOffer(library: library.libraryProblem == .damaged, notebooks: unreadable.filter(\.isRepairable))
            MBanner(kind: .warning, symbol: "exclamationmark.triangle", message: message,
                    actionTitle: offer.isEmpty ? nil : "Repair…", actionIdentifier: "repairLibraryButton",
                    action: { confirms = true })
                .confirmationDialog(offer.title, isPresented: $confirms, titleVisibility: .visible) {
                    Button("Repair") { repair(offer) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(offer.message)
                }
                .onChange(of: [library.unreadableIDs, library.damagedNotebookIDs], initial: true) { unreadable = library.unreadableNotebooks() }
        }
    }

    private var message: String {
        ([library.libraryProblem?.message, library.unreadableNotice].compactMap(\.self) + UnreadableNotebook.names(unreadable)).joined(separator: "\n")
    }

    /// What can't be repaired doesn't stop the rest. The library goes first: its repair looks up which folders and tags the
    /// damaged notebooks use. The notebooks are those the person agreed to: loading forgets damage found by opening one.
    private func repair(_ offer: RepairOffer) {
        var told: [String] = []
        if offer.library {
            session.perform {
                told.append(try library.repairLibrary().message)
                session.load()   // the first load stopped at the damaged file
            }
        }
        var repairs: [NotebookRepair] = []
        for notebook in offer.notebooks { session.perform { repairs.append(try library.repairNotebook(notebook.id)) } }
        if !repairs.isEmpty { told.append(NotebookRepair.message(repairs)) }
        if !told.isEmpty { session.tellLibrary(told.joined(separator: " ")) }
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
