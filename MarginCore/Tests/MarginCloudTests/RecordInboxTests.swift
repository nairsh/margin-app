import Foundation
import Testing
@testable import MarginCloud

/// A park interrupted between the asset file and its record leaves a file without one; every other file stays.
@Test @MainActor func onlyFilesWithoutARecordAreCleanedUp() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "RecordInbox-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let dir = root.appending(path: "inbox"), download = root.appending(path: "download")
    try Data([1, 2]).write(to: download)
    let inbox = RecordInbox(dir: dir)
    try inbox.park(name: "NB-x/asset/1", (schema: 7, payload: Data([3]), file: download), tag: nil)
    let orphan = dir.appending(path: "NB-x|asset|2.file")
    try Data([4]).write(to: orphan)

    inbox.removeOrphanFiles()
    #expect(!FileManager.default.fileExists(atPath: orphan.path))
    #expect(inbox.names == ["NB-x/asset/1"])
    #expect(try Data(contentsOf: dir.appending(path: "NB-x|asset|1.file")) == Data([1, 2]))
}
