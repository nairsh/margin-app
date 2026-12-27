import MarginCore
import SwiftUI

/// Every tab's and window's tool options, so a change in one never writes an older copy over another's (THE-34).
/// Which tool is selected stays with each `EditorState`.
@MainActor @Observable
final class ToolOptionsStore {
    var options: [String: ToolOptions] { didSet { scheduleSave() } }
    var drawWithFinger: Bool { didSet { Prefs.drawWithFinger.save(drawWithFinger) } }
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init() {
        let stored = Prefs.toolOptions.stored
            .flatMap { try? JSONDecoder().decode([String: ToolOptions].self, from: $0) } ?? [:]
        var options = stored
        for tool in EditorTool.allCases {
            var value = stored[tool.rawValue] ?? tool.defaultOptions
            // The highlighter's first three default colors aren't in the pop-up's palette (T2b): an untouched list gets today's.
            if tool == .highlighter, value.presets.map(\.color) == [.highlighterYellow, .highlighterGreen, .highlighterPink] { value.presets = [] }
            if value.presets.isEmpty { value.presets = tool.defaultPresets }
            options[tool.rawValue] = value
        }
        self.options = options
        drawWithFinger = TestHooks.current.reset ? !TestHooks.current.forcePencilOnly : EditorState.storedDrawWithFinger
    }

    /// Dragging a width slider changes the options many times a second: write once it rests.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            self?.flushOptionsSave()
        }
    }

    /// Writes a waiting change now.
    func flushOptionsSave() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        if let data = try? JSONEncoder().encode(options) { Prefs.toolOptions.save(data) }
    }
}
