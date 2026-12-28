#if DEBUG
import MarginCore
import SwiftUI

// What the UI tests read from the screen, or press, that isn't part of the app. Each view draws nothing unless its launch
// flag is on (`TestHooks`); the small ones are nearly invisible, so screenshots don't change.

#if os(iOS)
extension View {
    /// The text size of `-UIPreferredContentSizeCategoryName` (SwiftUI's environment stays at Large without this), or with
    /// `-MarginUITestLiveTypeSize` a button that changes it while the app runs.
    @ViewBuilder func testTypeSize() -> some View {
        if TestHooks.current.liveTypeSize {
            modifier(LiveTypeSize())
        } else if let category = TestHooks.current.contentSizeCategory,
                  let size = DynamicTypeSize(UIContentSizeCategory(rawValue: category)) {
            dynamicTypeSize(size)
        } else { self }
    }
}

/// Changes the scene's Dynamic Type environment without restarting it, so UI tests can exercise live layout updates.
private struct LiveTypeSize: ViewModifier {
    @State private var size: DynamicTypeSize = .large

    func body(content: Content) -> some View {
        content.dynamicTypeSize(size).overlay(alignment: .bottomTrailing) {
            Button("Change test text size") {
                size = size == .large ? .accessibility5 : .large
            }
            .padding(12)
            .accessibilityIdentifier("changeTestTextSize")
        }
    }
}
#endif

/// A 1 pt, non-interactive DEBUG element so UI tests can read the accessibility settings the app resolved
/// (Dynamic Type, Increase Contrast, Reduce Transparency). Only shown for disposable test launches.
struct MAccessibilityProbe: View {
    @Environment(\.mStroke) private var stroke
    @Environment(\.mReduceTransparency) private var reduceTransparency
    @Environment(\.mTypeMetrics) private var typeMetrics
    @Environment(\.colorScheme) private var scheme

    private var value: String {
        var text = "contrast=\(stroke.increasedContrast ? "increased" : "standard")"
        text += "; transparency=\(reduceTransparency ? "reduced" : "normal")"
        text += "; type=\(typeMetrics.category)"
        text += "; scheme=\(scheme == .dark ? "dark" : "light")"
        return text
    }

    var body: some View {
        Rectangle().fill(Color.black.opacity(0.001))
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel("Accessibility settings")
            .accessibilityValue(value)
            .accessibilityIdentifier("accessibilityProbe")
    }
}

/// Whether the search index has caught up with every save so far ("ready"), a pass is pending or running ("indexing"),
/// or the latest pass failed ("failed"). Ask AI and reflow read the index, so a test waits for "ready" when its answer
/// depends on every page being indexed.
struct SearchIndexProbe: View {
    let search: SearchController

    var body: some View {
        if TestHooks.current.reset {
            Rectangle().fill(Color.primary.opacity(0.01)).frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Search index")
                .accessibilityValue(search.isIndexing ? "indexing" : search.errorMessage != nil ? "failed" : "ready")
                .accessibilityIdentifier("searchIndexState")
        }
    }
}

/// The page order (first 8 characters of each page id), so a reorder can be checked by page rather than by position.
struct PageOrderProbe: View {
    let order: [UUID]

    var body: some View {
        if TestHooks.current.reset {
            Text("Page order").font(.caption2).foregroundStyle(.clear).allowsHitTesting(false)
                .accessibilityLabel("Page order")
                .accessibilityValue(order.map { String($0.uuidString.prefix(8)) }.joined(separator: ","))
                .accessibilityIdentifier("pageOrderProbe")
        }
    }
}

/// Which pane's selection shortcuts are mounted, and whether Delete reaches its selection: the simulator doesn't deliver
/// every hardware key.
struct SelectionKeysProbe: View {
    let title: String
    let reachSelection: Bool

    var body: some View {
        if TestHooks.current.reopenLeftPane || TestHooks.current.selectionKeys {
            Color.clear.frame(width: 1, height: 1).accessibilityElement()
                .accessibilityIdentifier("selectionShortcutOwner")
                .accessibilityLabel(title)
                .accessibilityValue(reachSelection ? "Delete on" : "Delete off")
        }
    }
}

extension AppSession {
    /// `-MarginSheetErrorTest`: something fails 1 s after a sheet opens, as an autosave can.
    func failWhileSheetIsOpen() {
        guard TestHooks.current.sheetError else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            if let editor { editor.errorMessage = "Test error in the notebook." }
            else { errorMessage = "Test error in the library." }
        }
    }
}

/// UI tests only (`-MarginTestWidth`, `-MarginTestWidthSwitch`): the app at a chosen width inside its window.
struct TestWidth: ViewModifier {
    private static let switched = Notification.Name("MarginTestWidthSwitched")
    @Binding var isSwitched: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isSwitched ? TestHooks.current.switchWidth : TestHooks.current.width)
            .onReceive(NotificationCenter.default.publisher(for: Self.switched)) { _ in isSwitched.toggle() }
            .onAppear {
                guard TestHooks.current.switchWidth != nil else { return }
                CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
                    DispatchQueue.main.async { NotificationCenter.default.post(name: TestWidth.switched, object: nil) }
                }, "com.nairsh.margin.test.switchWidth" as CFString, nil, .deliverImmediately)
            }
    }
}

extension View {
    /// UI tests only (`-MarginMemoryWarningTest`): shows how many editors are in memory, counted again every second,
    /// and passes on a memory warning sent by the test.
    @ViewBuilder func memoryWarningTest(_ shared: SharedLibrary) -> some View {
        #if os(iOS)
        if TestHooks.current.memoryWarning {
            overlay(alignment: .bottomLeading) { LiveEditorCount(shared: shared) }
        } else { self }
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct LiveEditorCount: View {
    let shared: SharedLibrary

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text("\(shared.liveEditorCount) editors").font(.caption).padding(8).accessibilityIdentifier("liveEditorCount")
                .accessibilityValue(shared.liveEditorHolds)
        }
        .allowsHitTesting(false)
        .onAppear {
            // The test posts this; a tap on a button here never arrived. Then the notification iOS itself sends.
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
                }
            }, "com.nairsh.margin.test.memoryWarning" as CFString, nil, .deliverImmediately)
        }
    }
}
#endif
#endif
