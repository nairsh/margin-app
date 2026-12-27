import SwiftUI

// Settings rows and the empty state (phase 4d). Colours are `DS.token`, type is `MTextStyle`.

// MARK: - Settings group and row

/// Figma: the grouped card of R5 / S1 / S4a. A section label (Section label style, `text/secondary`) above a
/// `surface/raised` card with `border/subtle` and radius 12; rows are split by `border/separator` hairlines.
/// An optional footer (Caption, `text/secondary`) sits under the card.
struct MSettingsGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).mText(.sectionLabel).foregroundStyle(DS.token.textSecondary)
                    .padding(.leading, 4).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(rows.indices, id: \.self) { index in
                        rows[index]
                        if index < rows.count - 1 { DS.token.borderSeparator.frame(height: 1) }
                    }
                }
            }
            .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: metrics.isMac ? 8 : 12))
            .overlay(RoundedRectangle(cornerRadius: metrics.isMac ? 8 : 12).strokeBorder(DS.token.borderSubtle))
            if let footer {
                Text(footer).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
    }
}

/// Figma: SettingsRow `39:3861`. 48 pt on iPad (28 on Mac), 16 pt sides: the title (Callout, `text/primary`), then
/// on the trailing side a value (`text/secondary`) with a chevron, or an accessory (switch, segmented control,
/// button).
struct MSettingsRow<Accessory: View>: View {
    let title: String
    var value: String? = nil
    var chevron = false
    var subtitle: String? = nil
    /// The accessory says the title itself (a switch), so VoiceOver skips the drawn one.
    var accessoryReadsTitle = false
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.mMetrics) private var metrics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if let value, typeSize.isAccessibilitySize {
                row { under(value) }   // B4: always, so rows under one another look the same
            } else if let value {
                // Beside the title when both fit whole, else under it: never cut (narrow windows, large text).
                ViewThatFits(in: .horizontal) {
                    row { titles; Spacer(minLength: 8); valueText(value) }
                    row { under(value) }
                }
            } else if typeSize.isAccessibilitySize {
                // B4: the control goes under the title. No ViewThatFits here: it would make a text field twice.
                VStack(alignment: .leading, spacing: 6) { titles; accessory() }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                row { titles.layoutPriority(1); Spacer(minLength: 8) }
            }
        }
        .padding(.horizontal, metrics.isMac ? 12 : 16)
        .padding(.vertical, metrics.isMac ? 4 : 6)
        .frame(minHeight: metrics.isMac ? 32 : 48)
        .contentShape(Rectangle())
        // Static rows are combined by their callers ("Folders, 3 folders"). A row with a control keeps the title and the
        // control as separate elements. A switch may hide the title (`accessoryReadsTitle`) if it has `mHitOutset()`:
        // without that, hiding the title dropped the control's hit points on iPad.
    }

    private func row(@ViewBuilder _ text: () -> some View) -> some View {
        HStack(spacing: 12) {
            text()
            accessory()
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DS.token.textTertiary).accessibilityHidden(true)
            }
        }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).mText(metrics.isMac ? .body : .callout).foregroundStyle(DS.token.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(accessoryReadsTitle)
            if let subtitle {
                Text(subtitle).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func under(_ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { titles; valueText(value) }
        Spacer(minLength: 0)
    }

    private func valueText(_ value: String) -> some View {
        Text(value).mText(metrics.isMac ? .body : .callout).foregroundStyle(DS.token.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A SettingsRow whose accessory is a switch. The toggle draws the title itself, so the row shows it once and
/// VoiceOver reads it once ("Erase highlighter only, switch, off"). A `labelsHidden()` switch next to a separate
/// title loses its hit point inside an iPad popover, so popovers use this row.
struct MSwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var identifier: String
    @Environment(\.mMetrics) private var metrics

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).mText(metrics.isMac ? .body : .callout).foregroundStyle(DS.token.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.marginSwitch)
        .mHitOutset()   // the switch is 28 pt high
        .accessibilityIdentifier(identifier)
        .padding(.horizontal, metrics.isMac ? 12 : 16)
        .padding(.vertical, metrics.isMac ? 4 : 6)
        .frame(minHeight: metrics.isMac ? 32 : 48)
    }
}

extension MSettingsRow where Accessory == EmptyView {
    init(title: String, value: String? = nil, chevron: Bool = false, subtitle: String? = nil) {
        self.init(title: title, value: value, chevron: chevron, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - Empty state

/// Figma: EmptyState `50:37788`. Centred: an icon (about 64 pt), the title (Headline), a message (Callout,
/// `text/secondary`, at most 420 pt wide) and up to two buttons 10 pt apart (`.mPrimary`, then `.mSecondary`).
struct MEmptyState<Icon: View, Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 0) {
            icon().accessibilityHidden(true)
            Text(title).mText(.headline).foregroundStyle(DS.token.textPrimary).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader).padding(.top, 20)
            Text(message).mText(.callout).foregroundStyle(DS.token.textSecondary).multilineTextAlignment(.center)
                .frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            HStack(spacing: 10, content: actions).padding(.top, 24)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}
