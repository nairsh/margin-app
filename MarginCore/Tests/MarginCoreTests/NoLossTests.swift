import Foundation
import Testing
@testable import MarginCore

/// "Take a week of real notes and lose nothing": what a killed app, a full disk, a new iPad and a restored backup leave.
@MainActor struct NoLossTests {
    /// What the next launch reads.
    private func onDisk(_ doc: NotebookDocument) throws -> [CanvasElement] {
        let read = try freshStore(doc.packageURL.deletingLastPathComponent().deletingLastPathComponent()).openNotebook(doc.notebook.id)
        return try read.content(for: read.notebook.pages[0].id).elements
    }
    private func box(_ text: String, id: UUID = UUID()) -> TextElement {
        TextElement(id: id, frame: CGRect(x: 10, y: 10, width: 200, height: 30), text: text)
    }

    // MARK: A page read while it is being written on

    /// A page is read off the main actor. Ink written, saved and scrolled away before that read returns is newer than
    /// what it read: the old content must not take its place, or the next save would write the page without the ink.
    @Test func aSlowPageReadDoesNotBringBackAnOlderPage() async throws {
        let store = try freshStore()
        let (made, page) = try store.newNotebook()
        let first = inkStroke(), second = inkStroke(20), third = inkStroke(40)
        try made.apply(.add([first]), to: page)
        try made.save()
        let doc = try freshStore(store.rootURL).openNotebook(made.notebook.id)

        // On a busy machine the read can already be answered when `yield` returns: then it was not slow, so start again.
        var slow: Task<PageContent, Error>, answered = false
        repeat {
            doc.trimCache(keeping: [])
            answered = false
            slow = Task {
                defer { answered = true }
                return try await doc.loadContent(for: page)
            }
            await Task.yield()                // the read starts
        } while answered
        keepBusy(0.3)                         // and ends, but its answer waits for the main actor
        try doc.apply(.add([second]), to: page)
        try doc.save()
        doc.trimCache(keeping: [])

        #expect(try await slow.value.elements == [first, second])
        try doc.apply(.add([third]), to: page)
        try doc.save()
        #expect(try onDisk(doc) == [first, second, third])
    }

    // MARK: Text that is still being typed

    @Test func anAppKilledWhileTypingKeepsTheText() throws {
        let (doc, page) = try freshStore().newNotebook()
        var draft = box("Hello")
        #expect(try doc.saveOpenText(draft, on: page, original: nil))
        try doc.save()
        #expect(try onDisk(doc) == [.text(draft)])
        #expect(try !doc.saveOpenText(draft, on: page, original: nil), "nothing new")
        draft.text = "Hello world"
        #expect(try doc.saveOpenText(draft, on: page, original: nil))
        try doc.save()
        #expect(try onDisk(doc) == [.text(draft)])
    }

    /// However often the open box was saved, closing it is one step, back to how it was before it was opened.
    @Test(arguments: [false, true]) func closingTheBoxIsOneUndoStep(existing: Bool) throws {
        let (doc, page) = try freshStore().newNotebook()
        let ink = inkStroke(), before = box("Before")
        try doc.apply(.add(existing ? [.text(before), ink] : [ink]), to: page)
        let start = try doc.content(for: page).elements
        var draft = existing ? before : box("")
        for text in ["B", "Bo", "Box"] {
            draft.text = text
            #expect(try doc.saveOpenText(draft, on: page, original: existing ? before : nil))
        }
        draft.text = "Boxes"
        try doc.commitTextDraft(draft, on: page, original: existing ? before : nil)
        let end = try doc.content(for: page).elements
        #expect(end == (existing ? [.text(draft), ink] : [ink, .text(draft)]))
        try doc.undo()
        #expect(try doc.content(for: page).elements == start)
        try doc.redo()
        #expect(try doc.content(for: page).elements == end)
        try doc.undo()
        try doc.undo()
        #expect(try doc.content(for: page).elements.isEmpty, "the step before it is the ink")
    }

    @Test func emptyingAnOpenBoxAndClosingItRemovesIt() throws {
        let (doc, page) = try freshStore().newNotebook()
        var draft = box("Typed")
        #expect(try doc.saveOpenText(draft, on: page, original: nil))
        draft.text = ""
        #expect(try !doc.saveOpenText(draft, on: page, original: nil), "an empty box is decided when it closes")
        try doc.commitTextDraft(draft, on: page, original: nil)
        #expect(try doc.content(for: page).elements.isEmpty && !doc.canUndo)
    }

    /// Something else (another device, a restored version) changed the box while it was open: both texts stay.
    @Test func aChangeFromElsewhereDuringTypingIsNotOverwritten() throws {
        let (doc, page) = try freshStore().newNotebook()
        let before = box("Before")
        try doc.apply(.add([.text(before)]), to: page)
        var mine = before, theirs = before
        mine.text = "Mine"; theirs.text = "Theirs"
        #expect(try doc.saveOpenText(mine, on: page, original: before))
        try doc.apply(.update([.text(theirs)]), to: page)
        mine.text = "Mine too"
        #expect(try !doc.saveOpenText(mine, on: page, original: before))
        try doc.commitTextDraft(mine, on: page, original: before)
        let texts = try doc.content(for: page).elements.compactMap { if case .text(let t) = $0 { t.text } else { nil } }
        #expect(texts.sorted() == ["Mine too", "Theirs"])
    }

    /// The open box is on the page, so another device can have changed it since: its words and its colour count too.
    @Test func closingTheBoxKeepsWhatElseHappenedToItsSavedText() throws {
        let (doc, page) = try freshStore().newNotebook()
        func texts() throws -> [TextElement] { try doc.content(for: page).elements.compactMap { if case .text(let t) = $0 { t } else { nil } } }
        let mine = box("Shopping")
        #expect(try doc.saveOpenText(mine, on: page, original: nil))
        var theirs = mine
        theirs.text = "Shopping milk"
        try doc.apply(.update([.text(theirs)]), to: page)
        try doc.commitTextDraft(mine, on: page, original: nil)
        #expect(try texts() == [theirs], "nothing typed since: the newer words stay")

        let before = theirs
        var draft = before
        draft.text = "Shopping list"
        #expect(try doc.saveOpenText(draft, on: page, original: before))
        var recoloured = draft
        recoloured.color = .inkRed
        try doc.apply(.update([.text(recoloured)]), to: page)
        draft.text = "Shopping list 2"
        try doc.commitTextDraft(draft, on: page, original: before)
        #expect(try texts().map(\.text) == ["Shopping list 2"] && texts()[0].color == .inkRed, "one box, in the new colour")
    }

    // MARK: The same files with other dates (an iPad set up from a device backup, a copied library)

    private func bigPage() throws -> (doc: NotebookDocument, page: UUID, file: URL) {
        let (doc, page) = try freshStore().newNotebook()
        try doc.apply(.add((0..<150).map { inkStroke(Float($0)) }), to: page)
        try doc.save()
        return (doc, page, Layout.pageFile(doc.packageURL, page))
    }
    private func setDate(_ file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_797_000_000)], ofItemAtPath: file.path)
    }

    @Test func theNewestStrokesSurviveOtherFileDates() throws {
        let (doc, page, file) = try bigPage()
        let newest = inkStroke(900)
        try doc.apply(.add([newest]), to: page)
        try doc.save()
        try #require(FileManager.default.fileExists(atPath: PageCodec.deltaURL(for: file).path))
        try setDate(file)
        #expect(try onDisk(doc).count == 151)
        // The next save writes the page whole: still with them.
        let store = try freshStore(doc.packageURL.deletingLastPathComponent().deletingLastPathComponent())
        let again = try store.openNotebook(doc.notebook.id)
        try again.apply(.add([inkStroke(950)]), to: page)
        try again.save()
        #expect(try onDisk(again).count == 152 && onDisk(again).contains(newest))
    }

    /// Killed between writing the page whole and deleting its delta: nothing twice, nothing erased comes back.
    @Test(arguments: [false, true]) func aDeltaOlderThanItsPageIsIgnored(erased: Bool) throws {
        let (doc, page, file) = try bigPage(), delta = PageCodec.deltaURL(for: file)
        let last = inkStroke(900)
        try doc.apply(.add([last]), to: page)
        try doc.save()
        let old = try Data(contentsOf: delta)
        try doc.apply(.remove([erased ? last.id : try doc.content(for: page).elements[0].id]), to: page)
        try doc.save()
        try #require(!FileManager.default.fileExists(atPath: delta.path))
        // The worst case: the page has the size the delta was written for.
        let sizes = try Data(contentsOf: file).count
        try old.replacingSize(sizes).write(to: delta)
        let read = try onDisk(doc)
        #expect(read.count == 150 && Set(read.map(\.id)).count == 150 && read.contains(last) != erased)
    }

    // MARK: A whole library, from a backup, on a clean install

    @Test func aBackupBringsAWholeLibraryBackOnACleanInstall() async throws {
        let store = try freshStore(), backups = testTempURL("MarginBackups")
        let school = try store.createFolder(name: "School", color: .inkRed, symbol: "book")
        let biology = try store.createFolder(name: "Biology", parent: school.id)
        let exam = try store.createFolder(name: "Exam")
        _ = try store.createFolder(name: "Empty")
        let green = try store.createTag(name: "Green", color: .inkGreen), page2 = try store.createTag(name: "Page tag")

        let pdf = makePDF([Spec(), Spec()])
        let lecture = try store.importPDF(data: pdf, title: "Lecture")
        let doc = try store.openNotebook(lecture.id), pages = doc.notebook.pages.map(\.id)
        let photo = try doc.addAsset(Data("photo".utf8), kind: .image)
        let text = TextElement(frame: CGRect(x: 1, y: 2, width: 100, height: 20), text: "Bold words", runs: [TextRun(start: 0, length: 4, bold: true)])
        try doc.apply(.add([inkStroke(1, points: 20), .text(text),
                            .image(ImageElement(frame: CGRect(x: 5, y: 5, width: 50, height: 40), assetID: photo.id))]), to: pages[0])
        try doc.setBookmark("Start", forPage: pages[1])
        try doc.setTags([page2.id], forPage: pages[1])
        try doc.save()
        let audio = store.rootURL.appending(path: "lecture.m4a")
        try Data("sound".utf8).write(to: audio)
        try store.addRecording(notebookID: lecture.id, fileAt: audio, startedAt: .now, duration: 60)
        try store.addCards([Card(front: "Q", back: "A")], to: lecture.id)
        try store.moveNotebook(lecture.id, toFolders: [biology.id, exam.id])
        try store.setTags(lecture.id, [green.id])
        try store.setFavorite(lecture.id, true)
        _ = try store.createNotebook(title: "Loose", coverColor: .black)

        let entry = try await BackupStore.make(from: store, at: backups)
        #expect(entry.problems.isEmpty)
        let fresh = try freshStore()
        let result = try await BackupStore.restore(entry, from: backups, into: fresh)
        #expect(result.restored == 2 && result.failed.isEmpty && result.warnings.isEmpty)

        // Folders: the tree, its looks, and who is where.
        let new = try freshStore(fresh.rootURL)
        func path(_ id: UUID) -> String {
            let folder = new.folders.first { $0.id == id }!
            return (folder.parentID.map { path($0) + "/" } ?? "") + folder.name
        }
        #expect(Set(new.folders.map { path($0.id) }) == Set(["", "/School", "/School/Biology", "/Exam", "/Empty"].map { result.folder + $0 }))
        let newSchool = try #require(new.folders.first { $0.name == "School" })
        #expect(newSchool.color == .inkRed && newSchool.symbol == "book")
        let copy = try #require(new.notebooks.first { $0.title == "Lecture" }), loose = try #require(new.notebooks.first { $0.title == "Loose" })
        #expect(Set(copy.folderIDs.map(path)) == [result.folder + "/School/Biology", result.folder + "/Exam"])
        #expect(loose.folderIDs.map(path) == [result.folder])
        // Tags, favourite.
        #expect(Set(new.tags.map(\.name)) == ["Green", "Page tag"] && new.tags.first { $0.name == "Green" }?.color == .inkGreen)
        #expect(copy.isFavorite && copy.tagIDs == Set(new.tags.filter { $0.name == "Green" }.map(\.id)))
        // Ink, text, photo, PDF, bookmark, audio, cards.
        let back = try new.openNotebook(copy.id), backPages = back.notebook.pages
        let elements = try back.content(for: backPages[0].id).elements
        try #require(elements.count == 3)
        guard case .stroke(let s) = elements[0], case .stroke(let s0) = try doc.content(for: pages[0]).elements[0],
              case .text(let t) = elements[1], case .image(let i) = elements[2] else { Issue.record("wrong kinds"); return }
        #expect(s.points == s0.points && s.color == s0.color && s.width == s0.width)
        #expect(t.text == text.text && t.runs == text.runs && t.frame == text.frame)
        #expect(try Data(contentsOf: back.assetURL(i.assetID)) == Data("photo".utf8))
        #expect(try backPages.map { try Data(contentsOf: back.assetURL(#require($0.pdfBacking).assetID)) } == [pdf, pdf])
        #expect(backPages.map { $0.pdfBacking?.pageIndex } == [0, 1])
        #expect(backPages[1].bookmark == "Start" && backPages[1].tagIDs == Set(new.tags.filter { $0.name == "Page tag" }.map(\.id)))
        let recording = try #require(try new.recordings(in: copy.id).first)
        #expect(try Data(contentsOf: back.assetURL(recording.assetID)) == Data("sound".utf8) && recording.duration == 60)
        #expect(try new.cards(in: copy.id).map(\.card.front) == ["Q"])
    }

    /// Backups made before the folders were in them, or with that file damaged, still bring every document back.
    @Test(arguments: [nil, Data("{".utf8)]) func aBackupWithoutItsFoldersStillRestores(file: Data?) async throws {
        let store = try freshStore(), backups = testTempURL("MarginBackups")
        let folder = try store.createFolder(name: "School")
        _ = try store.createNotebook(title: "A", coverColor: .black, folderID: folder.id)
        let entry = try await BackupStore.make(from: store, at: backups)
        let url = backups.appending(path: entry.id).appending(path: BackupStore.organisationName)
        if let file { try file.write(to: url) } else { try FileManager.default.removeItem(at: url) }
        let fresh = try freshStore()
        let result = try await BackupStore.restore(entry, from: backups, into: fresh)
        #expect(result.restored == 1 && fresh.folders.map(\.name) == [result.folder] && fresh.notebooks(inFolder: fresh.folders[0].id).count == 1)
        #expect(result.failed.isEmpty && result.warnings.count == (file == nil ? 0 : 1), "damage is told")
    }

    // MARK: A disk that is really full

    /// Only with a small disk of its own, given in MARGIN_SMALL_DISK:
    ///     hdiutil create -size 24m -fs APFS -volname MarginSmall -attach "$TMPDIR/small.dmg"
    ///     MARGIN_SMALL_DISK=/Volumes/MarginSmall swift test --filter aRealFullDisk
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARGIN_SMALL_DISK"] != nil, "needs a small disk"))
    func aRealFullDiskLosesNothing() async throws {
        let disk = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MARGIN_SMALL_DISK"]!, isDirectory: true)
        let root = disk.appending(path: "Library-\(UUID())", directoryHint: .isDirectory), filler = disk.appending(path: "filler")
        defer { try? FileManager.default.removeItem(at: filler); try? FileManager.default.removeItem(at: root) }
        let store = try freshStore(root)
        let (doc, page) = try store.newNotebook("Full")
        try doc.apply(.add((0..<150).map { inkStroke(Float($0), points: 40) }), to: page)
        try await doc.saveInBackground()
        let saved = try onDisk(doc)

        #expect(FileManager.default.createFile(atPath: filler.path, contents: nil))
        let handle = try FileHandle(forWritingTo: filler)
        for size in [1 << 20, 1 << 16, 1 << 12] { while (try? handle.write(contentsOf: Data(count: size))) != nil {} }
        try? handle.synchronize()

        // One stroke (the add-on file), an erase (the page whole), a photo, a new notebook.
        let photo = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try doc.apply(.add([inkStroke(900, points: 4000)]), to: page)
        await #expect(throws: CocoaError.self) { try await doc.saveInBackground() }
        try doc.apply(.remove([saved[0].id]), to: page)
        await #expect(throws: CocoaError.self) { try await doc.saveInBackground() }
        #expect(throws: (any Error).self) { try doc.addAsset(photo, kind: .image) }
        #expect(doc.hasUnsavedChanges)
        #expect(try onDisk(doc) == saved, "a killed app finds the last save, whole")
        let now = try doc.content(for: page).elements
        #expect(now.count == 150)

        try handle.close()
        try FileManager.default.removeItem(at: filler)
        #expect(await eventually { (try? doc.save()) != nil })   // APFS gives the space back a moment later
        #expect(try onDisk(doc) == now && !doc.hasUnsavedChanges)
    }
}

private extension Data {
    /// A delta that says its page file had `size` bytes (the first number after magic and version).
    func replacingSize(_ size: Int) -> Data {
        var data = self
        Swift.withUnsafeBytes(of: UInt64(size).littleEndian) { data.replaceSubrange(5..<13, with: $0) }
        return data
    }
}
