#if DEBUG
import Foundation

/// Damages the library's files before they are read (`-MarginDamagedFiles`), for `RepairUITests`: library.json and every
/// notebook.json lose their last 20 bytes, as after a write that was cut off. The index goes too, so the damage is found
/// at launch. With the index gone a title that was cut off is lost (ADR-032), and the encoder writes the keys in a random
/// order, so each title is put first. Only in the disposable test library, and once: a repair must last.
@MainActor enum DamageFixture {
    private static var done = false

    static func damage(root: URL) throws {
        guard TestHooks.current.damagedFiles, !done else { return }
        done = true
        let fm = FileManager.default
        try? fm.removeItem(at: root.appending(path: "index.bin"))
        let packages = try fm.contentsOfDirectory(at: root.appending(path: "Notebooks"), includingPropertiesForKeys: nil)
        for file in [root.appending(path: "library.json")] + packages.map({ $0.appending(path: "notebook.json") }) {
            try titleFirst(Data(contentsOf: file)).dropLast(20).write(to: file)
        }
    }

    private static func titleFirst(_ data: Data) throws -> Data {
        guard var json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json.removeValue(forKey: "title") as? String else { return data }   // library.json has none
        return try Data("{\"title\":".utf8) + JSONEncoder().encode(title) + Data(",".utf8) + JSONSerialization.data(withJSONObject: json).dropFirst()
    }
}
#endif
