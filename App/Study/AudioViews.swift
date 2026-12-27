import MarginCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

extension AudioRecording {
    /// The person's name for it, or when it was made.
    var name: String { title ?? startedAt.formatted(date: .abbreviated, time: .shortened) }
}

/// While recording: a red dot, how loud it is, the time so far, Pause and Stop.
struct RecordingBar: View {
    let audio: AudioController
    let since: Date
    /// Names the notebook when it isn't the one on screen.
    var title: String?
    var body: some View {
        let paused = audio.pausedAt != nil
        HStack(spacing: 10) {
            Circle().fill(paused ? DS.token.textTertiary : DS.token.accentRed).frame(width: 10, height: 10).accessibilityHidden(true)
            if !paused { MicrophoneLevel() }
            TimelineView(.periodic(from: since.addingTimeInterval(audio.pausedTime), by: 1)) { context in
                Text((title.map { "“\($0)” · " } ?? "") + "\(paused ? "Paused" : "Recording") \(StudyFormat.clock(audio.recordedTime(at: context.date)))").monospacedDigit()
                    .accessibilityIdentifier("recordingElapsed")
            }
            Spacer()
            Button { audio.togglePause() } label: { Label(paused ? "Resume" : "Pause", systemImage: paused ? "mic" : "pause.fill") }
                .buttonStyle(.mSecondary)
                .accessibilityLabel(paused ? "Resume recording" : "Pause recording").accessibilityIdentifier("pauseRecordingButton")
            Button { audio.stopRecording(); AccessibilityNotification.Announcement("Recording stopped").post() } label: { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(.mSecondary)
                .accessibilityLabel("Stop recording").accessibilityIdentifier("stopRecordingButton")
        }
        .mText(.calloutMedium).foregroundStyle(DS.token.textPrimary)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(DS.token.surfaceRaised)
        .overlay(alignment: .bottom) { DS.token.borderSeparator.frame(height: 1) }
        .audioEndsWithWindow(audio)
        .accessibilityElement(children: .contain).accessibilityIdentifier("recordingIndicator")
    }
}

/// Bars that move with what the microphone hears. Its own view, so only it is drawn again.
private struct MicrophoneLevel: View {
    /// The last few levels, the newest at the right.
    @State private var levels = [Double](repeating: 0, count: 5)

    var body: some View {
        HStack(spacing: 2) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule().fill(DS.token.accentRed).frame(width: 3, height: 3 + 15 * levels[index])
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
        .task {
            while !Task.isCancelled {
                let level = await AudioCapture.shared.level()
                levels = levels.dropFirst() + [level]
                try? await Task.sleep(for: .milliseconds(125))
            }
        }
    }
}

/// Playback: the recording's name, then play/pause with 15 s back and forward, scrubber with key moments, time, speed,
/// show all ink, recordings, close.
struct PlayerBar: View {
    let audio: AudioController
    let recording: AudioRecording
    let editor: EditorState
    /// Grows with the text size so the symbol never spills into the scrubber.
    @ScaledMetric(relativeTo: .title2) private var playSide: CGFloat = 40
    @State private var trackWidth: CGFloat = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(recording.name).mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1)
                .padding(.leading, 12).accessibilityIdentifier("playerName")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { playButtons; scrubber.frame(minWidth: 260); controls }
                VStack(spacing: 6) { scrubber.padding(.horizontal, 12); HStack(spacing: 16) { playButtons; Spacer(); controls } }
            }
        }
        // Room below: the slider's thumb must not be near the strip at the bottom that closes the app.
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 16).background(DS.token.surfaceRaised)
        .audioEndsWithWindow(audio)
        .overlay(alignment: .top) { DS.token.borderSeparator.frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("playerBar")
    }

    private var playButtons: some View {
        HStack(spacing: 0) {
            skipButton(-15, symbol: "gobackward.15", label: "Back 15 seconds", identifier: "skipBackButton")
            Button { audio.isPlaying ? audio.pause() : audio.resume() } label: {
                Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: max(44, playSide), height: max(44, playSide)).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(audio.isPlaying ? "Pause" : "Play").accessibilityIdentifier("playPauseButton")
            skipButton(15, symbol: "goforward.15", label: "Forward 15 seconds", identifier: "skipForwardButton")
        }
    }

    private func skipButton(_ seconds: TimeInterval, symbol: String, label: String, identifier: String) -> some View {
        Button { audio.skip(seconds) } label: { Image(systemName: symbol).mText(.titleMedium).tapTarget() }
            .buttonStyle(.plain).accessibilityLabel(label).accessibilityIdentifier(identifier)
    }

    private var scrubber: some View {
        HStack(spacing: 8) {
            Text(StudyFormat.clock(audio.time)).monospacedDigit().mText(.caption)
                .accessibilityLabel("Elapsed").accessibilityValue(StudyFormat.clock(audio.time)).accessibilityIdentifier("playerElapsed")
            Slider(value: Binding(get: { audio.time }, set: { audio.seek(to: $0) }), in: 0...max(recording.duration, 0.1))
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(StudyFormat.clock(audio.time)) of \(StudyFormat.clock(recording.duration))")
                .accessibilityIdentifier("playerScrubber")
                .overlay { marks }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trackWidth = $0 }
                .simultaneousGesture(SpatialTapGesture().onEnded { tapped(at: $0.location.x) })
            Text(StudyFormat.clock(recording.duration)).monospacedDigit().mText(.caption).foregroundStyle(DS.token.textSecondary)
                .accessibilityLabel("Length").accessibilityValue(StudyFormat.clock(recording.duration))
        }
    }

    /// Key moments, on the slider's track: where writing started after a pause. Tap one to jump there and see its page.
    /// The marks let touches through and the slider reads the tap (`tapped`), so its thumb can still be dragged over them.
    private var marks: some View {
        GeometryReader { proxy in
            ForEach(Array(audio.moments.enumerated()), id: \.offset) { index, moment in
                Capsule().fill(DS.token.accentBlue).frame(width: 3, height: 14)
                    .frame(width: 24, height: proxy.size.height)
                    .position(x: place(of: moment, width: proxy.size.width), y: proxy.size.height / 2)
                    .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityAction { jump(to: moment) }
                    .accessibilityLabel("Key moment at \(StudyFormat.clock(moment.position.time))")
                    .accessibilityIdentifier("keyMoment\(index)")
            }
        }
        .allowsHitTesting(false)
    }

    /// The slider's track starts and ends about half a thumb in from its edges.
    private func place(of moment: StrokeMoment, width: CGFloat) -> CGFloat {
        12 + max(1, width - 24) * CGFloat(moment.position.time / max(recording.duration, 0.1))
    }
    private func tapped(at x: CGFloat) {
        let near = audio.moments.map { (moment: $0, distance: abs(place(of: $0, width: trackWidth) - x)) }.min { $0.distance < $1.distance }
        if let near, near.distance <= 22 { jump(to: near.moment) }
    }

    private func jump(to moment: StrokeMoment) {
        audio.seek(to: moment.position.time)
        editor.scrollRequest = moment.pageID
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button(PlaybackSpeed.label(audio.rate)) { audio.cycleRate() }.monospacedDigit().frame(minWidth: 36)
                .accessibilityLabel("Playback speed").accessibilityValue(PlaybackSpeed.label(audio.rate)).accessibilityIdentifier("playbackSpeedButton")
            Button { audio.showAllInk.toggle() } label: { Image(systemName: audio.showAllInk ? "eye" : "eye.slash").tapTarget() }
                .accessibilityLabel("Show all ink").accessibilityValue(audio.showAllInk ? "On" : "Off")
                .accessibilityHint("When off, ink appears as the recording reaches it")
                .accessibilityIdentifier("showAllInkButton")
            Button { audio.showList = true } label: { Image(systemName: "list.bullet").tapTarget() }
                .accessibilityLabel("All recordings").accessibilityIdentifier("playerRecordingsButton")
            Button { audio.closePlayer() } label: { Image(systemName: "xmark").tapTarget() }
                .accessibilityLabel("Close player").accessibilityIdentifier("closePlayerButton")
        }.mText(.body)
    }
}

/// Every recording in the notebook, newest first: name or date, length, pages, play, rename, delete. Below them, on this device only,
/// recordings that aren't in any notebook (`RecordingRecoveryModel`).
struct RecordingsList: View {
    let audio: AudioController
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete: AudioRecording?
    @State private var renaming: AudioRecording?
    @State private var newName = ""
    /// The pages written on during each recording, once they are read.
    @State private var pages: [UUID: [Int]] = [:]
    private var recovery: RecordingRecoveryModel { .shared }
    private var newestFirst: [AudioRecording] { audio.recordings.reversed() }

    var body: some View {
        NavigationStack {
            Group {
                if audio.recordings.isEmpty && recovery.kept.isEmpty {
                    VStack(spacing: 0) {
                        WSEmpty(symbol: "mic", title: "No recordings yet", message: "Record while you write. When you play it back, tap your writing to hear what was said then.")
                        if audio.recordingSince == nil { startButton.buttonStyle(.mPrimary) }
                    }.frame(maxHeight: .infinity)
                } else {
                    List {
                        if audio.recordingSince == nil { Section { startButton } }
                        ForEach(Array(newestFirst.enumerated()), id: \.element.id) { index, recording in
                            let details = [recording.title == nil ? nil : recording.startedAt.formatted(date: .abbreviated, time: .shortened),
                                           StudyFormat.clock(recording.duration), StudyFormat.pages(pages[recording.id] ?? [])].compactMap { $0 }
                            HStack(spacing: 12) {
                                Button { audio.open(recording); dismiss() } label: {
                                    Image(systemName: "play.circle.fill").font(.title2)
                                }.buttonStyle(.borderless).accessibilityLabel("Play \(recording.name), \(StudyFormat.clock(recording.duration))")
                                    .accessibilityIdentifier("playRecording\(index)")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recording.name).lineLimit(2).accessibilityIdentifier("recordingName\(index)")
                                    Text(details.joined(separator: " · ")).mText(.caption).foregroundStyle(DS.token.textSecondary).monospacedDigit()
                                        .accessibilityIdentifier("recordingDetails\(index)")
                                    if recovery.recovered.contains(recording.id) {
                                        Label("Recovered", systemImage: "arrow.counterclockwise").mText(.caption).foregroundStyle(DS.token.textSecondary)
                                            .accessibilityIdentifier("recordingRecovered\(index)")
                                    }
                                    if audio.waiting.contains(recording.id) {
                                        Label("Waiting for download", systemImage: "icloud.and.arrow.down").mText(.caption).foregroundStyle(DS.token.textSecondary)
                                            .accessibilityIdentifier("recordingWaiting\(index)")
                                    }
                                }
                                Spacer()
                                MMenu {
                                    Button("Rename…", systemImage: "pencil") { newName = recording.title ?? ""; renaming = recording }.accessibilityIdentifier("renameRecording")
                                    Button("Delete…", systemImage: "trash", role: .destructive) { pendingDelete = recording }.accessibilityIdentifier("deleteRecording")
                                } label: {
                                    Image(systemName: "ellipsis.circle").foregroundStyle(DS.token.textSecondary).tapTarget()
                                }
                                .buttonStyle(.plain).accessibilityLabel("More for \(recording.name)").accessibilityIdentifier("recordingMenu\(index)")
                            }
                            .swipeActions { Button("Delete") { pendingDelete = recording }.tint(DS.token.accentRed) }
                            .accessibilityElement(children: .contain).accessibilityIdentifier("recordingRow\(index)")
                        }
                        KeptRecordings(audio: audio)
                    }
                }
            }
            .mSheetPage("Recordings", confirm: { dismiss() }, confirmIdentifier: "recordingsDone")
            .confirmationDialog("Delete this recording?", isPresented: $pendingDelete.isPresent(), titleVisibility: .visible) {
                Button("Delete Recording", role: .destructive) {
                    if let recording = pendingDelete { audio.delete(recording) }
                    pendingDelete = nil
                }.accessibilityIdentifier("confirmDeleteRecording")
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: { Text("Your ink stays. Only the audio is removed.") }
            .alert("Rename Recording", isPresented: $renaming.isPresent()) {
                TextField("Name", text: $newName).accessibilityIdentifier("recordingNameField")
                Button("Save") { if let renaming { audio.rename(renaming, to: newName) } }.accessibilityIdentifier("saveRecordingName")
                Button("Cancel", role: .cancel) {}
            } message: { Text("Without a name it shows its date.") }
        }
        .macSheetFrame(minWidth: 320, minHeight: 300)
        .task { await recovery.sweep(audio.library); recovery.markSeen() }
        .task(id: audio.recordings.map(\.id)) { pages = await audio.pagesWritten() }
    }

    private var startButton: some View {
        Button("Start Recording", systemImage: "mic") { audio.recordsAfterList = true; dismiss() }.accessibilityIdentifier("startRecordingButton")
    }
}

extension View {
    /// Shown when the microphone is off for Margin: a short message and a way to Settings. Never a crash.
    func microphoneDeniedAlert(_ audio: AudioController) -> some View {
        modifier(MicrophoneDeniedAlert(audio: audio))
    }
}

private struct MicrophoneDeniedAlert: ViewModifier {
    @Bindable var audio: AudioController
    @Environment(\.openURL) private var openURL
    func body(content: Content) -> some View {
        content.alert("Microphone is off", isPresented: $audio.micDenied) {
            Button("Open Settings") {
                #if os(iOS)
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                #else
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { openURL(url) }
                #endif
            }
            Button("Not Now", role: .cancel) {}
        } message: { Text("To record audio with your notes, allow Margin to use the microphone in Settings.") }
    }
}
