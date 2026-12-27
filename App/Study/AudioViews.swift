import MarginCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// While recording: a red dot, the time so far and Stop.
struct RecordingBar: View {
    let audio: AudioController
    let since: Date
    /// Names the notebook when it isn't the one on screen.
    var title: String?
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(DS.token.accentRed).frame(width: 10, height: 10).accessibilityHidden(true)
            TimelineView(.periodic(from: since, by: 1)) { context in
                Text((title.map { "“\($0)” · " } ?? "") + "Recording \(StudyFormat.clock(context.date.timeIntervalSince(since)))").monospacedDigit()
                    .accessibilityIdentifier("recordingElapsed")
            }
            Spacer()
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

/// Playback: play/pause, scrubber with key moments, time, speed, show all ink, recordings, close.
struct PlayerBar: View {
    let audio: AudioController
    let recording: AudioRecording
    let editor: EditorState
    /// Grows with the text size so the symbol never spills into the scrubber.
    @ScaledMetric(relativeTo: .title2) private var playSide: CGFloat = 40
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { playButton; scrubber.frame(minWidth: 260); controls }
            VStack(spacing: 6) { HStack(spacing: 10) { playButton; scrubber }; HStack(spacing: 16) { Spacer(); controls } }
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(DS.token.surfaceRaised)
        .audioEndsWithWindow(audio)
        .overlay(alignment: .top) { DS.token.borderSeparator.frame(height: 1) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("playerBar")
    }

    private var playButton: some View {
        Button { audio.isPlaying ? audio.pause() : audio.resume() } label: {
            Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: max(44, playSide), height: max(44, playSide)).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(audio.isPlaying ? "Pause" : "Play").accessibilityIdentifier("playPauseButton")
    }

    private var scrubber: some View {
        HStack(spacing: 8) {
            Text(StudyFormat.clock(audio.time)).monospacedDigit().mText(.caption)
                .accessibilityLabel("Elapsed").accessibilityValue(StudyFormat.clock(audio.time)).accessibilityIdentifier("playerElapsed")
            VStack(spacing: 0) {
                marks.frame(height: 28)
                Slider(value: Binding(get: { audio.time }, set: { audio.seek(to: $0) }), in: 0...max(recording.duration, 0.1))
                    .accessibilityLabel("Playback position")
                    .accessibilityValue("\(StudyFormat.clock(audio.time)) of \(StudyFormat.clock(recording.duration))")
                    .accessibilityIdentifier("playerScrubber")
            }
            Text(StudyFormat.clock(recording.duration)).monospacedDigit().mText(.caption).foregroundStyle(DS.token.textSecondary)
                .accessibilityLabel("Length").accessibilityValue(StudyFormat.clock(recording.duration))
        }
    }

    /// Key moments: where writing started after a pause. Tap one to jump there and see its page.
    private var marks: some View {
        GeometryReader { proxy in
            // The slider's track starts and ends about half a thumb in from its edges.
            let inset: CGFloat = 12, width = max(1, proxy.size.width - 2 * inset)
            ForEach(Array(audio.moments.enumerated()), id: \.offset) { index, moment in
                Button {
                    audio.seek(to: moment.position.time)
                    editor.scrollRequest = moment.pageID
                } label: {
                    Capsule().fill(Color.accentColor).frame(width: 4, height: 12).frame(width: 44, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .position(x: inset + width * CGFloat(moment.position.time / max(recording.duration, 0.1)), y: 14)
                    .accessibilityLabel("Key moment at \(StudyFormat.clock(moment.position.time))")
                    .accessibilityIdentifier("keyMoment\(index)")
            }
        }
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

/// Every recording in the notebook, newest first: date, length, play, delete. Below them, on this device only,
/// recordings that aren't in any notebook (`RecordingRecoveryModel`).
struct RecordingsList: View {
    let audio: AudioController
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDelete: AudioRecording?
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
                            let when = recording.startedAt.formatted(date: .abbreviated, time: .shortened)
                            HStack(spacing: 12) {
                                Button { audio.open(recording); dismiss() } label: {
                                    Image(systemName: "play.circle.fill").font(.title2)
                                }.buttonStyle(.borderless).accessibilityLabel("Play recording from \(when), \(StudyFormat.clock(recording.duration))")
                                    .accessibilityIdentifier("playRecording\(index)")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recording.startedAt, format: .dateTime.day().month().year().hour().minute())
                                    Text(StudyFormat.clock(recording.duration)).mText(.caption).foregroundStyle(DS.token.textSecondary).monospacedDigit()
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
                                Button(role: .destructive) { pendingDelete = recording } label: { Image(systemName: "trash") }
                                    .buttonStyle(.borderless).accessibilityLabel("Delete recording from \(when)").accessibilityIdentifier("deleteRecording\(index)")
                            }
                            .accessibilityElement(children: .contain).accessibilityIdentifier("recordingRow\(index)")
                        }
                        KeptRecordings(audio: audio)
                    }
                }
            }
            .mSheetPage().navigationTitle("Recordings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("recordingsDone") } }
            .confirmationDialog("Delete this recording?", isPresented: $pendingDelete.isPresent(), titleVisibility: .visible) {
                Button("Delete Recording", role: .destructive) {
                    if let recording = pendingDelete { audio.delete(recording) }
                    pendingDelete = nil
                }.accessibilityIdentifier("confirmDeleteRecording")
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: { Text("Your ink stays. Only the audio is removed.") }
        }
        .macSheetFrame(minWidth: 320, minHeight: 300)
        .task { await recovery.sweep(audio.library); recovery.markSeen() }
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
