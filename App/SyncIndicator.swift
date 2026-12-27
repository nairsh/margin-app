import MarginCloud
import MarginCore
import SwiftUI

extension SyncStatus {
    var symbol: String {
        switch self {
        case .synced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .offline, .off: "icloud.slash"
        case .error: "exclamationmark.icloud"
        }
    }
    var message: String {
        switch self {
        case .synced: SyncCopyTable.syncedMessage
        case .syncing: SyncCopyTable.syncingMessage
        case .offline: SyncCopyTable.offlineMessage
        case .error(.quotaExceeded): SyncCopyTable.quotaMessage
        case .error(.accountChanged): SyncCopyTable.accountChangedMessage
        case .error(.other(let reason)): SyncCopyTable.otherMessage(reason)
        // Until signing and the iCloud container exist the coordinator is never created (SharedLibrary.load).
        case .off: SyncCopyTable.offMessage
        }
    }
    var isError: Bool { if case .error = self { true } else { false } }
    /// The library and the editor only mention sync when there is something to do or to wait for. Synced, syncing and off
    /// (sync isn't available yet) show nothing: owner, 23 Dec 2026.
    var needsAttention: Bool { isError || self == .offline }
}

extension SharedLibrary {
    func syncStatus(notebook id: UUID? = nil) -> SyncStatus {
        #if DEBUG
        if let syncOverride { return syncOverride }
        #endif
        guard let sync else { return .off }
        return id.map { sync.status(notebook: $0) } ?? sync.status
    }
}

/// Library toolbar (whole library) or editor toolbar (one notebook). Tap for details.
struct SyncIndicator: View {
    let shared: SharedLibrary
    var notebookID: UUID? = nil
    /// On the navy editor chrome the idle glyph is white, not secondary grey.
    var onChrome = false
    @State private var details = false
    var body: some View {
        let status = shared.syncStatus(notebook: notebookID)
        Button { details = true } label: { Image(systemName: status.symbol).foregroundStyle(status.isError ? Color.orange : onChrome ? DS.token.textPrimary : Color.secondary) }
            .accessibilityLabel(status.message).dsTooltip(status.message)
            .accessibilityIdentifier(notebookID == nil ? "librarySyncIndicator" : "notebookSyncIndicator")
            .popover(isPresented: $details) {
                VStack(alignment: .leading, spacing: 12) {
                    Label(status.message, systemImage: status.symbol).font(.headline)
                    Text(SyncCopyTable.syncPopoverLocalFirst).foregroundStyle(.secondary)
                    if status == .error(.accountChanged) {
                        Button("Use current iCloud account") { shared.sync?.adoptCurrentAccount(); details = false }
                    }
                }.padding(20).frame(idealWidth: 320, maxWidth: 320).fixedSize(horizontal: false, vertical: true)
                    .presentationCompactAdaptation(.popover)
            }
    }
}

/// On the iPad editor toolbar when the sidebar is folded away and sync has a problem (B6): the same status and
/// menu as the sidebar footer, so the error and Restore from Backup… stay one tap away while the sidebar is hidden.
struct ToolbarSyncStatusButton: View {
    let shared: SharedLibrary
    var notebookID: UUID? = nil
    let openMenu: () -> Void

    var body: some View {
        let status = shared.syncStatus(notebook: notebookID)
        Button(action: openMenu) {
            Image(systemName: status.footerSymbol).font(.system(size: 15))
                .foregroundStyle(status.isError ? DS.token.accentRed : DS.token.textSecondary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(MToolButtonStyle(size: .regular))
        .accessibilityLabel(status.message).accessibilityIdentifier("libraryProfileButton")
        .accessibilityShowsLargeContentViewer { Label(status.message, systemImage: status.footerSymbol) }
    }
}
