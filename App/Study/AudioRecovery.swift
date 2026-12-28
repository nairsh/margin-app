import MarginCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Recordings that never made it into their notebook (THE-12): the app was killed while recording, or saving failed.
/// `LibraryStore.recoverRecordings` decides and moves; this lists and readies the files, and tells the user.
@MainActor @Observable
final class RecordingRecoveryModel {
    static let shared = RecordingRecoveryModel()
    /// The recovery list: files that couldn't go into a notebook. Shown at the end of every notebook's Recordings.
    private(set) var kept: [RecordingSweep.Kept] = []
    /// Recordings brought back since launch, marked "Recovered" in the list.
    private(set) var recovered: Set<UUID> = []
    @ObservationIgnored private var untoldAttached: [UUID: Int] = [:]
    @ObservationIgnored private var untoldKept = 0
    @ObservationIgnored private let controllers = NSHashTable<AudioController>.weakObjects()

    /// Runs at launch and when Recordings opens.
    /// ponytail: copying and hashing run on the main actor like a normal stop (an hour of audio is about 30 MB); move
    /// `storeAsset` off it if a launch after a crash hitches.
    func sweep(_ library: LibraryStore) async {
        // List first, then ask what is live: a recording that starts in between is then known as live.
        let listed = RecordingRecovery.found(in: AudioCapture.folder(for: library))
        guard !listed.isEmpty else { kept = []; untoldKept = 0; return }
        let live = await AudioCapture.shared.liveFiles()
        let measured = await Task.detached(priority: .utility) {
            RecordingRecovery.prepare(listed, live: live, duration: AudioCapture.duration(of:))
        }.value
        let sweep = library.recoverRecordings(measured, live: live)
        kept = sweep.kept
        for item in sweep.attached {
            recovered.insert(item.recording.id)
            untoldAttached[item.notebookID, default: 0] += 1
        }
        let told = Set(Prefs.toldRecordings.value)
        untoldKept = kept.filter { !told.contains($0.id) }.count
        for audio in controllers.allObjects {
            if untoldAttached[audio.document.notebook.id] != nil { audio.reload() }
            tell(audio)
        }
    }

    /// A notebook opened. Its notice closures are set right after this, so tell it on the next turn.
    func opened(_ audio: AudioController) {
        controllers.add(audio)
        Task { [weak audio] in if let audio { tell(audio) } }
    }

    private func tell(_ audio: AudioController) {
        if let count = untoldAttached.removeValue(forKey: audio.document.notebook.id) {
            audio.notify(RecordingRecovery.attachedNotice(count))
        } else if untoldKept > 0 {
            audio.notify(RecordingRecovery.keptNotice(untoldKept))
            markSeen()
        }
    }

    /// The user knows about the files in the list: no notice about them at the next launch.
    func markSeen() {
        untoldKept = 0
        Prefs.toldRecordings.save(kept.map(\.id))
    }

    /// Add to This Notebook.
    func add(_ item: RecordingSweep.Kept, to audio: AudioController) {
        do {
            let recording = try audio.library.attachRecording(item.found, to: audio.document.notebook.id)
            recovered.insert(recording.id)
            kept.removeAll { $0.id == item.id }
        } catch { audio.report("The recording couldn't be added. It is still in the list. \(error.localizedDescription)") }
        audio.reload()
    }

    /// The user confirmed: the only way a file that isn't in a notebook is ever removed.
    func delete(_ item: RecordingSweep.Kept, report: (String) -> Void) {
        do {
            try RecordingRecovery.remove(item.found.file, at: item.found.url)
            kept.removeAll { $0.id == item.id }
        } catch { report(error.localizedDescription) }
    }
}

/// The recovery list, a section of `RecordingsList`: date, length, why it is here; add to this notebook, share, delete.
struct KeptRecordings: View {
    let audio: AudioController
    @State private var pendingDelete: RecordingSweep.Kept?
    private var model: RecordingRecoveryModel { .shared }

    var body: some View {
        if !model.kept.isEmpty {
            Section {
                ForEach(Array(model.kept.enumerated()), id: \.element.id) { index, item in row(item, index) }
            } header: {
                Text("Not in a notebook")
            } footer: {
                Text("Only on this device, until you add them to a notebook or delete them.")
            }
        }
    }

    private func row(_ item: RecordingSweep.Kept, _ index: Int) -> some View {
        let when: String = item.found.startedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown date"
        return VStack(alignment: .leading, spacing: 6) {
            Text(when)
            if let length = item.found.playable {
                Text(StudyFormat.clock(length)).mText(.caption).foregroundStyle(DS.token.textSecondary).monospacedDigit()
            }
            Text(item.reason.message).mText(.caption).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                if item.found.playable != nil {
                    Button("Add to This Notebook") { model.add(item, to: audio) }
                        .accessibilityIdentifier("addKeptRecording\(index)")
                }
                ShareLink(item: item.found.url) { Label("Share", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("shareKeptRecording\(index)")
                Spacer()
                Button(role: .destructive) { pendingDelete = item } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Delete recording from \(when)").accessibilityIdentifier("deleteKeptRecording\(index)")
                    .confirmationDialog("Delete this recording?", isPresented: Binding(get: { pendingDelete?.id == item.id }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                        Button("Delete Recording", role: .destructive) {
                            model.delete(item, report: audio.report)
                            pendingDelete = nil
                        }.accessibilityIdentifier("confirmDeleteKeptRecording")
                        Button("Cancel", role: .cancel) { pendingDelete = nil }
                    } message: { Text("It isn’t saved anywhere else. You can’t undo this.") }
            }.buttonStyle(.borderless)
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("keptRecording\(index)")
    }
}

extension View {
    /// Closing the last window that shows this notebook ends its recording and playback, since nothing would show
    /// that the microphone is still on. The view disappearing says too little: a resize or a split rebuilds it too.
    func audioEndsWithWindow(_ audio: AudioController) -> some View { background(WindowCloseProbe(audio: audio)) }
}

#if os(macOS)
private typealias ProbeView = NSView
private typealias ProbeRepresentable = NSViewRepresentable
#else
private typealias ProbeView = UIView
private typealias ProbeRepresentable = UIViewRepresentable
#endif

private struct WindowCloseProbe: ProbeRepresentable {
    let audio: AudioController
    #if os(macOS)
    func makeNSView(context: Context) -> Probe { Probe(audio) }
    func updateNSView(_ view: Probe, context: Context) { view.audio = audio }
    #else
    func makeUIView(context: Context) -> Probe { Probe(audio) }
    func updateUIView(_ view: Probe, context: Context) { view.audio = audio }
    #endif

    final class Probe: ProbeView {
        private static let all = NSHashTable<Probe>.weakObjects()
        weak var audio: AudioController?
        /// The Mac window, or the iPad scene: that is what a window in the app switcher is, and it only goes to the
        /// background when the user leaves it.
        private weak var place: AnyObject?

        init(_ audio: AudioController) {
            self.audio = audio
            super.init(frame: .zero)
            #if os(iOS)
            isUserInteractionEnabled = false
            #endif
            Self.all.add(self)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        #if os(macOS)
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch(window, for: NSWindow.willCloseNotification)
        }
        #else
        override func didMoveToWindow() {
            super.didMoveToWindow()
            watch(window?.windowScene, for: UIScene.didDisconnectNotification)
        }
        #endif

        private func watch(_ place: AnyObject?, for closed: Notification.Name) {
            NotificationCenter.default.removeObserver(self, name: closed, object: nil)
            self.place = place
            if let place { NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: closed, object: place) }
        }

        @objc private func windowClosed() {
            guard let audio else { return }
            // Another window shows the same notebook: it goes on there.
            let elsewhere = Self.all.allObjects.contains { $0.audio === audio && $0.place != nil && $0.place !== place }
            if !elsewhere { audio.stopRecording(); audio.closePlayer() }
        }
    }
}
