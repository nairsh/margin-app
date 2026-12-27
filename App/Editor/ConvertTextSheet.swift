import MarginCore
import SwiftUI

/// "Convert to Text" on a lasso selection (ADR-027): reads the selected handwriting on device, lets the user fix
/// the text, then replaces the ink with a text box (or adds the box next to it) as one undo step.
/// Closing the sheet while it reads cancels Vision; nothing is written until Convert.
struct ConvertTextSheet: View {
    let editor: EditorState
    let pageID: UUID
    /// The selection when the sheet opened.
    let selection: [CanvasElement]
    @Environment(\.dismiss) private var dismiss
    private enum Phase {
        case reading
        case nothing
        case failed(String)
        case ready(HandwritingConversion.Recognition)
    }
    @State private var phase = Phase.reading
    @State private var text = ""
    @State private var keepHandwriting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .padding(.horizontal, 24).padding(.vertical, 16)   // in line with the header
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .mSheetPage("Convert to Text", cancelTitle: closes ? "Close" : "Cancel", cancel: { dismiss() }, confirmTitle: "Convert",
                        confirmDisabled: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, confirm: confirmAction,
                        cancelIdentifier: closes ? "convertCloseButton" : "convertCancelButton", confirmIdentifier: "convertTextButton")
        }
        .presentationDetents([.medium, .large])
        .macSheetFrame(minWidth: 380, idealWidth: 440, minHeight: 280)
        .task { await read() }
    }

    private var confirmAction: (() -> Void)? {
        guard case .ready = phase else { return nil }
        return { convert() }
    }
    /// There is nothing to convert.
    private var closes: Bool {
        switch phase {
        case .nothing, .failed: true
        case .reading, .ready: false
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .reading: reading
        case .nothing: message("No handwriting found in the selection.", id: "convertNoText")
        case .failed(let error): message(error, id: "convertError")
        case .ready: form
        }
    }

    private var reading: some View {
        ProgressView("Reading handwriting…").accessibilityIdentifier("convertProgress")
    }

    private func message(_ value: String, id: String) -> some View {
        Text(value).accessibilityIdentifier(id)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fix any mistakes, then convert.").mText(.callout).foregroundStyle(DS.token.textSecondary)
            TextField("Recognized text", text: $text, axis: .vertical)
                .lineLimit(2...8)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: 44)
                .accessibilityLabel("Recognized text")
                .accessibilityIdentifier("convertTextField")
            // The label sets the row's height: a frame outside the Toggle only pads around it, leaving the switch (and its
            // accessibility frame) 28 pt tall on iOS 26, under the 44 pt minimum touch target.
            Toggle(isOn: $keepHandwriting) {
                Text("Keep handwriting").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .contentShape(Rectangle())
            .accessibilityIdentifier("convertKeepHandwriting")
            Text(keepHandwriting ? "The text box goes next to your handwriting." : "The text box replaces your handwriting. Undo brings it back.")
                .mText(.footnote).foregroundStyle(DS.token.textSecondary)
        }
    }

    private func read() async {
        do {
            let outcome = try await recognize()
            guard !Task.isCancelled else { return }
            switch outcome {
            case .noHandwriting:
                phase = .nothing
            case .recognized(let recognition):
                text = recognition.text
                phase = .ready(recognition)
            }
        } catch is CancellationError {
            // Closed while reading: nothing to show or write.
        } catch {
            phase = .failed("Couldn't read the handwriting. \(error.localizedDescription)")
        }
    }

    private func recognize() async throws -> HandwritingConversion.Outcome {
        #if DEBUG
        if let fixture = try await ConvertTextFixture.recognize(selection) { return fixture }
        #endif
        return try await HandwritingConversion.recognize(selection)
    }

    private func convert() {
        guard case .ready(let recognition) = phase, editor.commitText() else { return }
        let value = text, keep = keepHandwriting, document = editor.document, page = pageID
        var added: TextElement?
        let done = editor.change {
            added = try document.convertHandwriting(recognition, text: value, keepHandwriting: keep, on: page)
        }
        guard done else { return }
        if added != nil {
            editor.clearSelection()
            editor.notice = EditorNotice(text: keep ? "Text box added." : "Handwriting converted to text.", kind: .undoable)
        }
        dismiss()
    }
}
