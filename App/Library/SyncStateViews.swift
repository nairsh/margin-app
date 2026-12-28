import MarginCore
import SwiftUI
import UniformTypeIdentifiers

// Figma: 139:92074 (B7 Restore from backup), 139:91079 (B6 Sync error in the editor, iCloud full), 137:48236 (S2a Offline).
// Package P8e: the sync and storage state screens. All copy is in `SyncCopyTable` (MarginCore).

// MARK: - B7: Restore from backup sheet

/// Figma: `139:92172` (inside B7 `139:92074`). Header Cancel / Restore from Backup / Restore; BACKUP LOCATION with
/// the location row and Change…; CHOOSE A BACKUP with the newest; the info note about restoring into a new folder. The
/// frame's "What to restore" is left out until documents can be chosen: it had one choice that worked.
struct RestoreBackupSheet: View {
    @Bindable var library: BackupSheetModel
    let close: () -> Void

    @State private var choosing = false

    var body: some View {
        MSheet {
            MSheetHeader(title: SyncCopyTable.restoreTitle, cancelTitle: library.finished ? "Done" : SyncCopyTable.restoreCancel, cancel: close,
                         confirmTitle: SyncCopyTable.restoreConfirm, confirmDisabled: library.entries.isEmpty || library.busy || library.selected == nil,
                         confirm: { library.restore(entryID: library.selected) },
                         cancelIdentifier: "restoreCancel", confirmIdentifier: "restoreConfirm")
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    MSectionLabel(title: SyncCopyTable.restoreBackupLocation)
                    locationRow
                    MSectionLabel(title: SyncCopyTable.restoreChooseBackup).padding(.top, 8)
                    backups
                    info

                    switch library.phase {
                    case .idle:
                        EmptyView()
                    case .working(let done, let total, let title):
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: Double(done), total: Double(max(1, total))).tint(DS.token.accentFill)
                                .accessibilityIdentifier("restoreProgress")
                            Text(title).mText(.caption).foregroundStyle(DS.token.textSecondary)
                        }
                    case .done(let message):
                        Label(message, systemImage: "checkmark.circle.fill").mText(.callout)
                            .foregroundStyle(DS.token.textPrimary).accessibilityIdentifier("restoreResult")
                    case .failed(let message):
                        Text(message).mText(.callout).foregroundStyle(DS.token.accentRed)
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        #if os(macOS)
        .frame(width: 560)
        #else
        .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        #endif
        .presentationBackground(DS.token.surfaceRaised)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("restoreBackupSheet")
        .task { await library.openAutomaticFolder(); reload() }
        .onDisappear { library.closed() }
        // The fixture makes the backups off the main actor; reload when they are ready.
        .onReceive(NotificationCenter.default.publisher(for: .backupLocationChanged)) { _ in reload() }
    }

    private func reload() { library.reload() }

    private var locationRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox").font(.system(size: 17)).foregroundStyle(DS.token.textSecondary).frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(library.folder?.lastPathComponent ?? SyncCopyTable.restoreNoFolder).mText(.bodyMedium).foregroundStyle(DS.token.textPrimary)
            Spacer(minLength: 8)
            Button(library.folder == nil ? SyncCopyTable.restoreChoose : SyncCopyTable.restoreChange) { choosing = true }.buttonStyle(.mPlain).disabled(library.busy)
                .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                    if case .success(let url) = result { library.use(url) }
                }
                .accessibilityIdentifier("restoreChangeLocation")
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(DS.token.surfaceWindow, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("restoreLocation")
    }

    @ViewBuilder private var backups: some View {
        if library.entries.isEmpty {
            Text(library.unreachable ?? (library.folder == nil ? SyncCopyTable.restoreChooseFolder : SyncCopyTable.restoreBackupsEmpty))
                .mText(.callout).foregroundStyle(DS.token.textSecondary)
                .padding(.horizontal, 14).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.token.surfaceWindow, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("restoreNoBackups")
        } else {
            VStack(spacing: 0) {
                ForEach(Array(library.entries.enumerated()), id: \.element.id) { index, entry in
                    Button { library.selected = entry.id } label: { backupRow(entry, selected: entry.id == library.selected) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("backupRow_\(entry.id)")
                        .accessibilityAddTraits(entry.id == library.selected ? .isSelected : [])
                    if index < library.entries.count - 1 { DS.token.borderSeparator.frame(height: 1) }
                }
            }
            .background(DS.token.surfaceWindow, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.token.borderSubtle))
        }
    }

    private func backupRow(_ entry: BackupEntry, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 18)).foregroundStyle(selected ? DS.token.accentBlue : DS.token.textTertiary)
                .frame(width: 20, height: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(SyncCopyTable.backupDate(entry.date)).mText(.bodyMedium).foregroundStyle(DS.token.textPrimary)
                Text(SyncCopyTable.backupMeta(documents: entry.documents, folders: entry.folders, bytes: entry.bytes)
                     + (entry.problems.isEmpty ? "" : " · incomplete"))
                    .mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private var info: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").font(.system(size: 15)).foregroundStyle(DS.token.textSecondary)
                .frame(width: 18, height: 18).accessibilityHidden(true)
            Text(SyncCopyTable.restoreInfo(folder: SyncCopyTable.restoreFolderName(date: .now)))
                .mText(.callout).foregroundStyle(DS.token.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("restoreInfo")
        }
    }
}

/// The state behind the B7 sheet: the backup location, its list, and the restore run. `Identifiable` so the
/// library presents the sheet with `.sheet(item:)`: the sheet's identity is the model, not a separate flag.
@MainActor @Observable final class BackupSheetModel: Identifiable {
    let id = UUID()
    enum Phase: Equatable {
        case idle
        case working(done: Int, total: Int, title: String)
        case done(String)
        case failed(String)
    }
    let library: LibraryStore
    private(set) var entries: [BackupEntry] = []
    /// The backup chosen in the list (the first entry until the person picks another).
    var selected: String?
    private(set) var phase: Phase = .idle
    private var task: Task<Void, Never>?
    /// A folder from the picker: the one automatic backups use, or one chosen here to restore from. Access lasts as long
    /// as this sheet.
    @ObservationIgnored nonisolated(unsafe) private var access: URL?
    /// Whose backups are listed; nil until there is one.
    private(set) var folder: URL?
    /// Why the automatic backups' folder can't be shown (its disk isn't connected), instead of "No backups yet".
    private(set) var unreachable: String?
    private let backup: AutomaticBackup

    init(shared: SharedLibrary) {
        library = shared.library
        backup = shared.backup
        #if DEBUG
        folder = shared.backupLocationOverride
        #endif
    }

    var busy: Bool { if case .working = phase { true } else { false } }
    var finished: Bool { if case .done = phase { true } else { false } }

    deinit { access?.stopAccessingSecurityScopedResource() }

    func openAutomaticFolder() async {
        backup.isRestoring = true
        guard folder == nil, backup.folderName != nil else { return }
        do { use(try await backup.withFolder { $0 }) } catch { unreachable = error.localizedDescription }
    }

    /// The sheet is gone. A restore that still runs keeps the backups it reads from being pruned.
    func closed() {
        Task {
            await task?.value
            backup.isRestoring = false
        }
    }

    func use(_ url: URL) {
        unreachable = nil
        access?.stopAccessingSecurityScopedResource()
        access = url.startAccessingSecurityScopedResource() ? url : nil
        folder = url
        phase = .idle
        reload()
    }

    /// Off the main actor: the folder may be on a slow disk or in iCloud.
    func reload() {
        guard let folder else { return }
        Task {
            let found = await Task.detached { BackupStore.list(in: folder) }.value
            if self.folder == folder { show(found) }
        }
    }

    private func show(_ found: [BackupEntry]) {
        // Only publish when the list changed: a reload while the sheet is open re-renders the sheet and would
        // clear the person's pick.
        if found != entries { entries = found }
        if selected == nil || !entries.contains(where: { $0.id == selected }) { selected = entries.first?.id }
    }

    func restore(entryID: String?) {
        guard !busy, let folder, let entry = entries.first(where: { $0.id == entryID }) else { return }
        phase = .working(done: 0, total: max(1, entry.documents), title: SyncCopyTable.restoreWorking(entry.documents))
        task = Task { @MainActor in
            do {
                let result = try await withProgress { [weak self] done, total in
                    guard let self, busy else { return }
                    phase = .working(done: done, total: total, title: SyncCopyTable.restoreWorking(total))
                } _: { try await BackupStore.restore(entry, from: folder, into: library, progress: $0) }
                let summary = SyncCopyTable.restoreDoneText(restored: result.restored, folder: result.folder, failed: result.failed)
                phase = result.failed.isEmpty && result.warnings.isEmpty
                    ? .done(summary)
                    : .failed(([summary] + result.warnings).joined(separator: "\n"))
            } catch {
                phase = .failed("\(SyncCopyTable.restoreFailed) \(error.localizedDescription)")
            }
        }
    }
}

extension Notification.Name {
    /// The B7 fixture finished writing its backups.
    static let backupLocationChanged = Notification.Name("MarginBackupLocationChanged")
}

// MARK: - B7: the sync status menu (V3.5/SidebarFooter)

/// Figma: V3.5/SidebarFooter `146:166617` menu. The footer's status opens this panel instead of a system `Menu`:
/// its rows keep their accessibility identifiers (a system menu does not expose item identifiers), and it follows
/// V3.5/Popover. Sync Now, Use Current iCloud Account (only after an account change), Restore from Backup…, then any
/// recovered-copy notifications. `SyncMenuOverlay` hosts it inside the
/// window, not in a system popover: popover content is a separate presentation host, and a sheet a row opens
/// there is torn down with the popover instead of being presented by the library.
struct SyncStatusMenu: View {
    let session: AppSession
    let close: () -> Void
    let openRecovered: (RecoveryNotice) -> Void
    let openBackup: () -> Void

    var body: some View {
        let shared = session.shared
        let status = shared.syncStatus()
        let notices = shared.visibleRecoveryNotices
        MPopover {
            if status != .off {
                Text(status.message).mText(.sectionLabel).foregroundStyle(DS.token.textTertiary)
                    .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("syncMenuStatus")
                MMenuItem(title: "Sync Now", symbol: "arrow.triangle.2.circlepath") { shared.sync?.schedule(); close() }
                    .disabled(shared.sync == nil)
                    .accessibilityIdentifier("syncNowButton")
            }
            if status == .error(.accountChanged) {
                MMenuItem(title: "Use Current iCloud Account", symbol: "person.icloud") { shared.sync?.adoptCurrentAccount(); close() }
                    .accessibilityIdentifier("adoptAccountButton")
            }
            MMenuItem(title: "Restore from Backup…", symbol: "archivebox") { openBackup() }
                .accessibilityIdentifier("restoreBackupMenuButton")
            if !notices.isEmpty {
                Text("Recovered").mText(.sectionLabel).foregroundStyle(DS.token.textTertiary)
                    .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(notices, id: \.id) { notice in
                    MMenuItem(title: "Open Recovered Notebook", symbol: "arrow.uturn.backward.circle") { close(); openRecovered(notice) }
                        .accessibilityHint(notice.copyTitle)
                        .accessibilityIdentifier("openRecoveredNotebookButton")
                }
                MMenuItem(title: "Dismiss All", symbol: "xmark.circle") { shared.dismissRecoveryNotices(); close() }
                    .accessibilityIdentifier("dismissRecoveriesButton")
            }
        }
    }
}

// MARK: - B7: the sync menu overlay

/// The sync menu drawn over the whole workspace (LibraryView's overlay), anchored to the footer's status button.
/// It is an in-window overlay, not a system popover: popover content is presented from another context, so a
/// sheet a row opens there is torn down with the popover. A transparent scrim closes it on an outside tap.
struct SyncMenuOverlay: View {
    /// Where the menu hangs from: the sidebar footer (bottom-leading) or the iPad editor toolbar (top-trailing).
    enum Anchor: Equatable { case footer, toolbar }
    let session: AppSession
    let anchor: Anchor
    let close: () -> Void
    let openRecovered: (RecoveryNotice) -> Void
    let openBackup: () -> Void

    var body: some View {
        // The outer reader keeps the safe area: its top in window space (plus any inset it still reports) is where
        // the workspace, and so the editor toolbar, starts. The inner one covers the whole window (scrim) and
        // places the panel.
        GeometryReader { outer in
            let topInset = outer.frame(in: .global).minY + outer.safeAreaInsets.top
            panel(topInset: topInset)
        }
    }

    private func panel(topInset: CGFloat) -> some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            // Footer: the status sits at the bottom-leading corner of the sidebar (260 pt on iPad, 240 on Mac).
            // Toolbar: the status sits at the trailing end of the 56 pt editor toolbar.
            let mac = MPlatformMetrics.current.isMac
            let sidebar: CGFloat = mac ? 240 : 260
            let panel: CGFloat = 280
            let x = anchor == .toolbar ? max(8, proxy.size.width - panel - 8)
                : min(max(8, sidebar / 2 - panel / 2), max(8, proxy.size.width - panel - 8))
            ZStack(alignment: anchor == .toolbar ? .topLeading : .bottomLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityLabel("Close menu").accessibilityIdentifier("syncMenuScrim")
                SyncStatusMenu(session: session, close: close, openRecovered: openRecovered, openBackup: openBackup)
                    #if os(macOS)
                    .mMenuKeys(close: close)
                    #endif
                    .mPanel(cornerRadius: 16, elevation: .popover)
                    .fixedSize()
                    .padding(.leading, x - frame.minX)
                    // This reader ignores the safe area, so the toolbar starts below the status bar inset. The footer's
                    // sync row sits above Settings (iPad) or at the bottom (Mac).
                    .padding(anchor == .toolbar ? .top : .bottom, anchor == .toolbar ? topInset + 56 + 4 - frame.minY : mac ? 48 : 128)
            }
        }
        .ignoresSafeArea()
    }
}
