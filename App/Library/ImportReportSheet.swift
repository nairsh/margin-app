import MarginCore
import SwiftUI

struct LibraryImport {
    enum Result {
        case imported, warning(String), failed(String)
        /// A PDF that opens only with a password; the report asks for it.
        case locked(LockedPDF, wrongPassword: Bool)

        var detail: String? {
            switch self {
            case .imported: nil
            case .warning(let detail), .failed(let detail): detail
            case .locked(_, let wrong): wrong ? "That password didn’t open this PDF. Try again." : "This PDF opens only with its password."
            }
        }

        var lockedPDF: LockedPDF? { if case .locked(let file, _) = self { file } else { nil } }
        var isLocked: Bool { lockedPDF != nil }

        var kind: Kind {
            switch self {
            case .imported: .imported
            case .warning: .warning
            case .failed, .locked: .failed
            }
        }
    }

    enum Kind: CaseIterable {
        case imported, warning, failed

        var title: String {
            switch self {
            case .imported: "Imported"
            case .warning: "With warnings"
            case .failed: "Failed"
            }
        }

        var color: Color {
            switch self {
            case .imported: Color(red: 0x2D / 255, green: 0xA4 / 255, blue: 0x4E / 255)
            case .warning: MTagBadge.Palette.orange
            case .failed: DS.token.accentRed
            }
        }

        var symbol: String {
            switch self {
            case .imported: "checkmark.circle"
            case .warning: "exclamationmark.triangle"
            case .failed: "xmark.circle"
            }
        }
    }

    /// Grows when files are added while the import runs.
    var names: [String]
    let folderID: UUID?
    let destination: String
    let started = SuspendingClock.now
    var results: [Result] = []
    var pageProgress: (done: Int, total: Int)?
    var finished = false
    var cancelled = false
    /// The protected PDF that is being opened with its password now.
    var unlocking: LockedPDF.ID?
    func index(of file: LockedPDF) -> Int? { results.firstIndex { $0.lockedPDF?.id == file.id } }

    var progressFraction: Double {
        let active = pageProgress.map { Double($0.done) / Double(max(1, $0.total)) } ?? 0
        return (Double(results.count) + active) / Double(names.count)
    }

    private var failures: Int { results.count { $0.kind == .failed } }
    /// The worst result, for the finished report's icon.
    var worst: Kind { failures > 0 ? .failed : results.contains { $0.kind == .warning } ? .warning : .imported }

    var heading: String {
        if cancelled { return "Import canceled" }
        if finished {
            return switch failures {
            case 0: "Import finished"
            case names.count where results.allSatisfy(\.isLocked): names.count == 1 ? "This PDF needs its password" : "These PDFs need their passwords"
            case names.count: "Import failed"
            default: "\(names.count - failures) of \(names.count) files imported"
            }
        }
        return names.count == 1 ? "Importing “\(names[0])”" : "Importing \(names.count) files"
    }
}

/// Figma S3a 137:52971 and S3b 137:56681.
struct ImportReportSheet: View {
    let batch: LibraryImport
    let cancel: () -> Void
    let close: () -> Void
    let showInLibrary: () -> Void
    /// Set when something that may exist nowhere else (a scan) isn't in the library.
    var retry: (() -> Void)?
    /// A protected PDF of the report, and the password for it.
    let unlock: (LockedPDF, String) -> Void
    @State private var asking: LockedPDF?
    @State private var rowsHeight: CGFloat?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        MSheet {
            HStack(spacing: 12) {
                Image(systemName: batch.cancelled ? "xmark.circle" : batch.finished ? batch.worst.symbol : "square.and.arrow.down")
                    .font(.system(size: 23))
                    .foregroundStyle(batch.cancelled ? DS.token.textSecondary : batch.finished ? batch.worst.color : DS.token.accentBlue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(batch.heading).mText(.headline).accessibilityAddTraits(.isHeader)
                    Text("\(batch.names.count) \(batch.names.count == 1 ? "file" : "files") → \(batch.destination)")
                        .mText(.caption).foregroundStyle(DS.token.textSecondary)
                }
            }
        } content: {
            if batch.finished, !batch.results.isEmpty {
                HStack(spacing: 10) {
                    ForEach(LibraryImport.Kind.allCases.filter { kind in batch.results.contains { $0.kind == kind } }, id: \.self) { kind in
                        let count = batch.results.count { $0.kind == kind }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(count.formatted()).mText(.headline).foregroundStyle(kind.color)
                            Text(kind.title.lowercased()).mText(.caption).foregroundStyle(DS.token.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(kind.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityElement(children: .combine)
                    }
                }
            } else if !batch.finished {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(batch.results.count) of \(batch.names.count)").mText(.calloutMedium)
                        Spacer()
                        // Guessed again while a big PDF, which reports no pages, is being read.
                        TimelineView(.periodic(from: .now, by: 2)) { _ in
                            if let left = TimeLeft.text(fraction: batch.progressFraction, elapsed: batch.started.duration(to: .now)) {
                                Text(left).mText(.caption).foregroundStyle(DS.token.textSecondary)
                            }
                        }
                    }
                    LibraryProgressBar(fraction: batch.progressFraction)
                        .accessibilityHidden(true)
                }
                .accessibilityIdentifier("importProgress")
            }
            if !rowOrder.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let order = rowOrder
                            ForEach(order, id: \.self) { index in
                                if index != order.first { DS.token.borderSubtle.frame(height: 1) }
                                if batch.finished { reportRow(index) } else { progressRow(index) }
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
                    }
                    // The file being imported stays in view.
                    .onChange(of: batch.results.count) { _, done in if !batch.finished { proxy.scrollTo(done) } }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(idealHeight: listHeight, maxHeight: listHeight)   // the sheet is a little taller than its content
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.token.borderSubtle))
            }
            HStack(spacing: 10) {
                if !batch.finished {
                    Text("You can keep working while this finishes. Keep Margin open until it’s done.")
                        .mText(.caption).foregroundStyle(DS.token.textSecondary)
                }
                Spacer(minLength: 0)
                Button(batch.finished ? "Done" : "Cancel", action: batch.finished ? close : cancel)
                    .buttonStyle(.mPlain)
                    .disabled(batch.unlocking != nil)
                    .accessibilityIdentifier(batch.finished ? "importDone" : "cancelImportButton")
                if batch.finished, let retry {
                    Button("Try Again", action: retry).buttonStyle(.mPrimary).disabled(batch.unlocking != nil).accessibilityIdentifier("importRetry")
                } else if batch.finished {
                    Button("Show in Library", action: showInLibrary).buttonStyle(.mPrimary).disabled(batch.unlocking != nil)
                        .accessibilityIdentifier("importShowInLibrary")
                } else {
                    Button("Hide", action: close).buttonStyle(.mSecondary)
                }
            }
        }
        .foregroundStyle(DS.token.textPrimary)
        .presentationBackground(DS.token.surfaceRaised)
        // A container, so the id doesn't replace the ids of the rows and buttons inside.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("importReportSheet")
        .pdfPasswordAlert($asking, unlock: unlock)
    }

    /// As tall as its rows, up to about five.
    private var listHeight: CGFloat { min(186, rowsHeight ?? CGFloat(rowOrder.count) * (batch.finished ? 64 : 38)) }

    private var rowOrder: [Int] {
        let results = batch.results.indices
        guard batch.finished else { return Array(batch.names.indices) }
        return results.filter { batch.results[$0].detail != nil } + results.filter { batch.results[$0].detail == nil }
    }

    /// S3a: what it is, its name, and how far it is.
    private func progressRow(_ index: Int) -> some View {
        let result = index < batch.results.count ? batch.results[index].kind : nil
        let active = index == batch.results.count
        let page = active ? batch.pageProgress : nil
        let status = result?.title ?? page.map { "\($0.done) of \(pageCountText($0.total))" } ?? (active ? "Importing…" : "Waiting")
        let type = (batch.names[index] as NSString).pathExtension.lowercased()
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) : AnyLayout(HStackLayout(spacing: 10))
        return HStack(spacing: 10) {
            // A Margin file, or the folder one was unpacked to.
            MDocIcon(pdf: !["", "marginexport"].contains(type)).foregroundStyle(DS.token.textSecondary)
            layout {
                Text(batch.names[index]).mText(.callout).lineLimit(large ? nil : 1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(status).mText(.caption).foregroundStyle(DS.token.textSecondary).monospacedDigit().layoutPriority(1)
            }
            Image(systemName: result?.symbol ?? (active ? "arrow.triangle.2.circlepath" : "clock"))
                .foregroundStyle(result?.color ?? (active ? DS.token.accentBlue : DS.token.textSecondary))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// S3b: how it went, and why.
    private func reportRow(_ index: Int) -> some View {
        let result = batch.results[index]
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: result.kind.symbol).foregroundStyle(result.kind.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(batch.names[index]).mText(.calloutMedium)
                if let detail = result.detail { Text(detail).mText(.caption).foregroundStyle(DS.token.textSecondary) }
            }
            Spacer(minLength: 4)
            if result.detail == nil { Text(result.kind.title).mText(.caption).foregroundStyle(DS.token.textSecondary) }
            if let file = result.lockedPDF, batch.unlocking == file.id {
                ProgressView().controlSize(.small)
            } else if let file = result.lockedPDF {
                Button("Enter Password") { asking = file }.buttonStyle(.mSecondary).disabled(batch.unlocking != nil)
                    .accessibilityIdentifier("importEnterPassword_\(batch.names[index])")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: result.isLocked ? .contain : .combine)
    }
}

struct LibraryProgressBar: View {
    let fraction: Double
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(DS.token.controlActive)
                .overlay(alignment: .leading) {
                    Capsule().fill(DS.token.accentFill)
                        .frame(width: geometry.size.width * max(0, min(1, fraction)))
                }
        }
        .frame(height: height)
    }
}
