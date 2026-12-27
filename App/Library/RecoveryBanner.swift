import MarginCore
import SwiftUI

/// Library banner: sync deleted a notebook for good on another device, and this device's unseen work in it was kept
/// in a copy. One notice offers Open; several are summed up in one line with a Show menu of the copies.
struct RecoveryBanner: View {
    let notices: [RecoveryNotice]
    let open: (RecoveryNotice) -> Void
    let dismiss: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                icon
                message
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    icon
                    message
                }
                HStack(spacing: 12) {
                    Spacer()
                    buttons
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .wsCard(fill: DS.token.surfaceRaised)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recoveryBanner")
    }

    private var icon: some View {
        Image(systemName: "doc.on.doc").font(.system(size: 15, weight: .medium)).foregroundStyle(DS.token.accentBlue).accessibilityHidden(true)
    }

    private var message: some View {
        Text(RecoveryNotice.message(notices))
            .mText(.callout).foregroundStyle(DS.token.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("recoveryMessage")
    }

    @ViewBuilder private var buttons: some View {
        if notices.count == 1, let notice = notices.first {
            Button("Open") { open(notice) }
                .buttonStyle(.mSecondary)
                .accessibilityHint("Opens “\(notice.copyTitle)”")
                .accessibilityIdentifier("recoveryOpenButton")
        } else {
            MMenu {
                ForEach(notices) { (notice: RecoveryNotice) in
                    Button(notice.copyTitle) { open(notice) }.accessibilityIdentifier("recoveryShow_\(notice.copyTitle)")
                }
            } label: { Text("Show") }
            .buttonStyle(.mSecondary).fixedSize()
            .accessibilityHint("Lists the copies")
            .accessibilityIdentifier("recoveryShowMenu")
        }
        MToolButton(symbol: "xmark", label: "Dismiss") { dismiss() }
            .accessibilityIdentifier("recoveryDismissButton")
    }
}
