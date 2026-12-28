import MarginCore
import SwiftUI

enum EditorPanel: Identifiable {
    case history(UUID), deleted, tags(UUID), link(UUID, CGRect), backlinks(UUID), export, shareImage(UUID), template([UUID]), newPage(UUID?)
    /// "Copy to Notebook…" and "Move to Notebook…".
    case sendPages([UUID], moving: Bool)
    /// Cards from the page's highlights, or from the lassoed highlighter strokes.
    case makeCards(UUID, Set<UUID>?), flashcards
    /// Convert to Text (ADR-027): the page and the lassoed elements when it opened.
    case convertText(UUID, [CanvasElement])
    var id: String {
        switch self {
        case .history(let id): "history-\(id)"
        case .deleted: "deleted"
        case .tags(let id): "tags-\(id)"
        case .link(let id, _): "link-\(id)"
        case .backlinks(let id): "backlinks-\(id)"
        case .export: "export"
        case .shareImage(let id): "share-image-\(id)"
        case .template(let ids): "template-\(ids)"
        case .newPage: "new-page"
        case .sendPages(let ids, let moving): "send-\(moving)-\(ids)"
        case .makeCards(let id, _): "make-cards-\(id)"
        case .flashcards: "flashcards"
        case .convertText(let id, _): "convert-text-\(id)"
        }
    }
}

/// Serial, bounded previews. No page canvas or input recognisers are installed here.
private actor RecoveryRenderer {
    static let shared = RecoveryRenderer()
    func render(page: PageInfo, content: PageContent, assets: URL) -> RenderedThumbnail {
        guard !Task.isCancelled else { return RenderedThumbnail(image: nil) }
        let pdf = page.pdfBacking.flatMap { CGPDFDocument(assets.appending(path: $0.assetID) as CFURL) }
        return RenderedThumbnail(image: PageRenderer.thumbnail(page: page, content: content, maxPixelSize: 1100,
            image: { id in
                // Decode one asset at a time: even image-heavy pages have bounded bitmap memory.
                guard let data = try? Data(contentsOf: assets.appending(path: id)) else { return nil }
                return ImageImport.decode(data, maxPixels: 1100)
            }, pdf: { _ in pdf }))
    }
}

struct ReadOnlyPage: View {
    let page: PageInfo
    let document: NotebookDocument
    var version: PageVersion? = nil
    /// What VoiceOver calls this preview; callers add the version time or deleted date.
    var label = "Read-only page preview"
    /// Drawn earlier (`draw`): shown until this view has its own.
    var ready: CGImage?
    /// The page is drawn, or it is clear that it can't be.
    var finished: () -> Void = {}
    @State private var image: CGImage?
    /// The page or version `image` shows.
    @State private var shown: UUID?
    @State private var message: String?
    var body: some View {
        ZStack {
            if let image = image ?? (message == nil ? ready : nil) {
                Image(decorative: image, scale: 1).resizable().scaledToFit().shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                    .overlay(Rectangle().strokeBorder(.separator, lineWidth: 0.5))   // the page edge in dark mode
            }
            else if let message { WSEmpty(symbol: "doc", title: "Preview unavailable", message: message).frame(maxHeight: .infinity) }
            else { ProgressView("Loading preview…") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel(label).accessibilityIdentifier("recoveryPreview")
        .onDisappear {
            image = nil
            if version == nil {
                // Scrolling through the trash must not retain every visited page.
                document.trimCache(keeping: Set(document.notebook.pages.map(\.id)))
            }
        }
        .task(id: version?.id.uuidString ?? "\(page.id)-\(page.modifiedAt)") {
            // After an edit the last picture of the page stays until the new one is drawn.
            if shown != version?.id ?? page.id { image = nil }
            shown = version?.id ?? page.id
            message = nil
            do {
                var info = page
                let drawn: CGImage?
                if let version {
                    let snapshot = try await document.content(of: version)
                    info.paper = snapshot.paper
                    drawn = await Self.draw(info, PageContent(pageID: page.id, elements: snapshot.elements), of: document)
                } else { drawn = try await Self.draw(page, of: document) }
                try Task.checkCancellation()
                image = drawn
                if image == nil { message = "This page can't be shown." }
                finished()
            } catch is CancellationError {} catch { image = nil; message = error.localizedDescription; finished() }
        }
    }

    static func draw(_ page: PageInfo, of document: NotebookDocument) async throws -> CGImage? {
        await draw(page, try await document.loadContent(for: page.id, includingTrashed: true), of: document)
    }
    private static func draw(_ page: PageInfo, _ content: PageContent, of document: NotebookDocument) async -> CGImage? {
        await RecoveryRenderer.shared.render(page: page, content: content, assets: document.assetURL("")).image
    }
}

/// The versions of one page. Restoring changes that page only, and the sheet says so: people come here worried about
/// their notes. Restore waits until the version can be seen, and isn't offered for what is on the page already.
struct PageHistoryView: View {
    let editor: EditorState
    let pageID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [PageVersion] = []
    @State private var selected: PageVersion?
    @State private var loading = true
    @State private var restoring = false
    @State private var missing = 0
    @State private var error: String?
    /// The newest version, when the page still looks like it.
    @State private var current: UUID?
    /// The chosen version is what the page looks like now.
    @State private var isOnPage = false
    /// The versions whose content was read, and whose preview was drawn. Both for the chosen one: it can be restored.
    @State private var checked: UUID?
    @State private var previewed: UUID?
    private struct Check: Equatable { let version: UUID?; let pageChanged: Date? }
    private var ready: Bool { selected != nil && checked == selected?.id && previewed == selected?.id }
    private var title: String {
        editor.page(pageID) == nil ? "Deleted Page History" : "Page \(editor.pageNumber(of: pageID)) History"
    }
    private var page: PageInfo? { editor.page(pageID) ?? editor.document.trashedPages.first { $0.id == pageID }?.info }
    private var days: [Date] { Array(Set(versions.map { Calendar.current.startOfDay(for: $0.at) })).sorted(by: >) }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                if loading { ProgressView("Loading history…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if versions.isEmpty {
                    WSEmpty(symbol: "clock.arrow.circlepath", title: editor.document.lastHistoryError == nil ? "No earlier versions yet" : "History is unavailable", message: editor.document.lastHistoryError ?? "Margin keeps a version of this page as you work. Come back here to get an earlier one.").frame(maxHeight: .infinity)
                } else {
                    if geometry.size.width > 650 {
                        HStack(spacing: 0) { timeList.frame(width: 245); preview.padding(24) }
                    } else {
                        VStack(spacing: 0) { preview.padding(12).frame(maxHeight: geometry.size.height * 0.55); timeList }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if let message = error ?? editor.document.lastHistoryError { Text(message).mText(.callout).foregroundStyle(DS.token.accentRed) }
                    if missing > 0 { Text("Part of this version is missing. You can still restore the rest as a copy.").mText(.callout).foregroundStyle(DS.token.textSecondary) }
                    ViewThatFits(in: .horizontal) {
                        HStack { restoreButtons }
                        VStack { restoreButtons }
                    }
                    Text(isOnPage ? "This is how the page looks now." : "Restoring changes this page only. You can undo it.").mText(.caption).foregroundStyle(DS.token.textSecondary)
                }.padding(16).frame(maxWidth: .infinity).background(.bar)
            }
            .mSheetPage(title, confirmDisabled: restoring, confirm: { dismiss() })
            .task {
                guard editor.commitText() else { error = editor.errorMessage; editor.errorMessage = nil; loading = false; return }   // said here, not in an alert too
                editor.document.checkpoint()
                versions = await editor.document.versions(of: pageID)
                if let newest = versions.first, let content = try? await editor.document.content(of: newest),
                   await editor.document.shows(content, on: pageID) { current = newest.id }
                selected = versions.first
                loading = false
            }
            // Again when sync changes the page under the open sheet: "current" and Restore follow it.
            .task(id: Check(version: selected?.id, pageChanged: page?.modifiedAt)) {
                missing = 0; isOnPage = false; checked = nil
                guard let selected else { return }
                do {
                    let content = try await editor.document.content(of: selected)
                    let same = await editor.document.shows(content, on: pageID)
                    try Task.checkCancellation()
                    missing = content.missing; isOnPage = same; checked = selected.id
                    if selected.id == versions.first?.id { current = same ? selected.id : nil }
                    else if let newest = versions.first {
                        let shown = await editor.document.shows(try await editor.document.content(of: newest), on: pageID)
                        try Task.checkCancellation()
                        current = shown ? newest.id : nil
                    }
                } catch is CancellationError {} catch { self.error = error.localizedDescription; checked = selected.id }
            }
        }
        #if os(iOS)
        .interactiveDismissDisabled(restoring)
        .presentationSizing(.page)
        .presentationDetents([.large])
        #else
        .frame(minWidth: 700, idealWidth: 1000, minHeight: 600, idealHeight: 760)
        #endif
    }
    private var timeList: some View {
        let times = PageVersion.times(versions)
        return List {
            ForEach(days, id: \.self) { day in
                Section(day.formatted(date: .abbreviated, time: .omitted)) {
                    ForEach(versions.filter { Calendar.current.isDate($0.at, inSameDayAs: day) }) { version in
                        Button { selected = version; error = nil } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(times[version.id] ?? "").foregroundStyle(DS.token.textPrimary)
                                        if version.id == current { Text("Current").mText(.captionEmphasis).foregroundStyle(DS.token.accentBlue) }
                                    }
                                    Text([version.elementCount == 1 ? "1 item" : "\(version.elementCount) items", version.reason.note].compactMap(\.self).joined(separator: " · ")).mText(.caption).foregroundStyle(DS.token.textSecondary)
                                }
                                Spacer()
                                if selected == version { Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.token.accentBlue).accessibilityHidden(true) }
                            }.padding(.vertical, 4)
                        }.accessibilityIdentifier("historyVersion").accessibilityAddTraits(selected == version ? .isSelected : [])
                            .listRowBackground(selected == version ? DS.token.controlSelected : nil)
                    }
                }
            }
        }.listStyle(.sidebar).background(DS.token.surfaceSidebar)
    }
    @ViewBuilder private var preview: some View {
        if let page, let selected {
            ReadOnlyPage(page: page, document: editor.document, version: selected,
                         label: "Preview of the version from \(selected.at.formatted(date: .abbreviated, time: .shortened))",
                         finished: { previewed = selected.id }).id(selected.id)
        }
    }
    @ViewBuilder private var restoreButtons: some View {
        Button("Restore") { restore(copy: false) }.buttonStyle(.mPrimary).accessibilityIdentifier("restoreVersionButton")
            .disabled(!ready || isOnPage || restoring || missing > 0)
        Button("Restore as Copy") { restore(copy: true) }.buttonStyle(.mSecondary).accessibilityIdentifier("restoreVersionCopyButton").disabled(!ready || restoring)
    }
    private func restore(copy: Bool) {
        guard let selected, editor.commitText() else { return }
        restoring = true
        Task {
            defer { restoring = false }
            do {
                let target: UUID
                if copy { target = try await editor.document.restoreAsCopy(selected).id }
                else { try await editor.document.restore(selected); target = pageID }
                editor.clearSelection()
                editor.change { editor.scrollRequest = target }
                editor.notice = EditorNotice(text: copy ? "Version added as a new page." : "Page version restored. Undo brings back your newer work.", kind: .undoable)
                dismiss()
            } catch HistoryError.historyUnavailable { error = "History is unavailable. Your current page is safe. Try Restore as Copy to recover this version." }
            catch HistoryError.incompleteVersion(let count) { missing = count }
            catch { self.error = "This version couldn't be restored. \(error.localizedDescription)" }
        }
    }
}

struct DeletedPagesView: View {
    let editor: EditorState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.mPhoneLayout) private var compact
    var body: some View {
        NavigationStack {
            ScrollView {
                if editor.document.trashedPages.isEmpty {
                    WSEmpty(symbol: "trash", title: "No deleted pages", message: "Deleted pages stay in this notebook until you restore them.").frame(maxHeight: .infinity)
                }
                // Two columns on a 375 pt iPhone.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 140 : 160, maximum: 220), spacing: compact ? 16 : nil)], spacing: 24) {
                    ForEach(editor.document.trashedPages) { page in
                        let deleted = page.trashedAt.map { "deleted \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "deleted"
                        VStack(spacing: 12) {
                            ReadOnlyPage(page: page.info, document: editor.document, label: "Page, \(deleted)").frame(height: 205)
                            if let date = page.trashedAt { Text(date, style: .date).mText(.caption).foregroundStyle(DS.token.textSecondary) }
                            Button("Restore") {
                                guard editor.commitText() else { return }
                                if editor.change({ editor.scrollRequest = try editor.document.restoreTrashedPage(page.id).id }) {
                                    editor.syncTrashNotices.remove(page.id)
                                    editor.notice = EditorNotice(text: "Deleted page restored.", kind: .undoable)
                                    dismiss()
                                }
                            }.buttonStyle(.mSecondary).accessibilityLabel("Restore page \(deleted)").accessibilityIdentifier("restoreDeletedPageButton")
                        }
                    }
                }.padding(compact ? 16 : 24)
            }.mSheetPage("Deleted Pages", confirm: { dismiss() })
        }.macSheetFrame(minWidth: 300, idealWidth: 760, minHeight: 480, idealHeight: 680)
    }
}

private extension VersionReason {
    /// Only what helps to pick a version; the ones kept while writing need no words.
    var note: String? {
        switch self {
        case .beforeRestore: "before a restore"
        case .beforeSync: "before changes from another device"
        case .undoSkipped: "kept when undoing"
        case .baseline, .pause, .interval, .close: nil
        }
    }
}
