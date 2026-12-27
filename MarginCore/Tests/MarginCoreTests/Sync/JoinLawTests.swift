import Foundation
import Testing
@testable import MarginCore

/// Random writes for one register: unique stamps, except the last two share a replica-0 stamp
/// with different values, the only real source of ties (sync rule S2).
private struct Writes<V> {
    var list: [(V, Stamp)]
    init(_ values: [V], _ rng: inout SplitMix64) {
        list = values.map { ($0, Stamp(millis: UInt64.random(in: 1...1_000_000, using: &rng), counter: 0,
                                       replica: UInt64.random(in: 1...UInt64.max, using: &rng))) }
        let tie = Stamp(millis: UInt64.random(in: 1...1_000_000, using: &rng), counter: 0, replica: 0)
        list[list.count - 1].1 = tie
        list[list.count - 2].1 = tie
    }
    func pick(_ rng: inout SplitMix64) -> (V, Stamp) { list.randomElement(using: &rng)! }
}

private func date(_ rng: inout SplitMix64) -> Date { Date(timeIntervalSinceReferenceDate: Double(Int.random(in: 0...1_000, using: &rng))) }

private func laws<T: Equatable>(_ seed: UInt64, _ make: (inout SplitMix64) -> T, _ join: (T, T) -> T, sourceLocation: SourceLocation = #_sourceLocation) {
    var rng = SplitMix64(seed: seed)
    let (a, b, c) = (make(&rng), make(&rng), make(&rng))
    #expect(join(a, b) == join(b, a), "commutative, seed \(seed)", sourceLocation: sourceLocation)
    #expect(join(join(a, b), c) == join(a, join(b, c)), "associative, seed \(seed)", sourceLocation: sourceLocation)
    #expect(join(a, a) == a, "idempotent, seed \(seed)", sourceLocation: sourceLocation)
}

private func elementGen(kind: Int, id: UUID, seed: UInt64) -> (inout SplitMix64) -> ElementState {
    var r = SplitMix64(seed: seed)
    // Geometry is points plus startedAt (M7); the two tied writes differ only in startedAt.
    let pts = Writes((0..<4).map { i -> ([StrokePoint], Date?) in
        let base = Float(min(i, 2) * 10)
        let points: [StrokePoint] = (0..<3).map { (j: Int) -> StrokePoint in StrokePoint(x: base + Float(j), y: 1) }
        let started: Date? = i == 2 ? nil : Date(timeIntervalSinceReferenceDate: Double(i))
        return (points, started)
    }, &r)
    let style = Writes([(InkTool.pen, ColorRGBA.black, Float(2)), (.pencil, .black, 2), (.pen, .white, 3), (.highlighter, .ruleBlue, 9)], &r)
    let frame = Writes((0..<4).map { CGRect(x: $0 * 5, y: 0, width: 10, height: 10) }, &r)
    let textStyle = Writes([(17.0, ColorRGBA.black), (12, .white), (20, .black), (17, .ruleBlue)], &r)
    let text = Writes(["a", "b", "hello", "z"], &r)
    let asset = Writes(["x", "y", "z", "w"], &r)
    let z = Writes(["a0", "a1", "a0V", "b00"].map(OrderKey.init), &r)
    let removed = Writes([false, true, false, true], &r)
    return { rng in
        let element: CanvasElement
        var meta = ElementMeta(z: OrderKey("a0"), stamp: .zero, chunk: ["m0", "abc"].randomElement(using: &rng)!)
        switch kind {
        case 0:
            let (p, gs) = pts.pick(&rng), (st, ss) = style.pick(&rng)
            element = .stroke(Stroke(id: id, tool: st.0, color: st.1, width: st.2, points: p.0, startedAt: p.1))
            meta.gs = gs; meta.ss = ss
        case 1:
            let (f, gs) = frame.pick(&rng), (st, ss) = textStyle.pick(&rng), (t, ts) = text.pick(&rng)
            element = .text(TextElement(id: id, frame: f, text: t, fontSize: st.0, color: st.1, fillColor: st.0 == 12 ? .highlighterYellow : nil,
                                         runs: t.count > 2 && st.0 != 12 ? [TextRun(start: 0, length: 2, bold: true, highlight: .highlighterYellow)] : []))
            meta.gs = gs; meta.ss = ss; meta.ts = ts
        default:
            let (f, gs) = frame.pick(&rng), (a, ss) = asset.pick(&rng)
            element = .image(ImageElement(id: id, frame: f, assetID: a))
            meta.gs = gs; meta.ss = ss
        }
        (meta.z, meta.zs) = z.pick(&rng)
        (meta.removed, meta.rs) = removed.pick(&rng)
        return ElementState(element: element, meta: meta)
    }
}

@Test func elementStateJoinLaws() {
    for seed in 0..<300 as Range<UInt64> {
        let gen = elementGen(kind: Int(seed % 3), id: UUID(), seed: seed)
        laws(seed, gen) { $0.joined($1) }
        var rng = SplitMix64(seed: seed &+ 99)
        let (a, b) = (gen(&rng), gen(&rng))
        #expect(a.joined(b).isLive == b.joined(a).isLive)
    }
}

@Test func elementLivenessRules() {
    let id = UUID()
    let h1 = Stamp(millis: 1, counter: 0, replica: 1), h2 = Stamp(millis: 2, counter: 0, replica: 1)
    var stroke = ElementState(element: inkStroke(id: id), meta: ElementMeta(z: OrderKey("a0"), stamp: h1, chunk: "c"))
    stroke.meta.removed = true; stroke.meta.rs = h1
    var recoloured = ElementState(element: inkStroke(id: id, color: .white), meta: stroke.meta)
    recoloured.meta.removed = false; recoloured.meta.ss = h2
    #expect(!stroke.joined(recoloured).isLive)   // delete wins over a concurrent recolour
    let tid = UUID()
    var text = ElementState(element: .text(TextElement(id: tid, frame: .zero, text: "a")), meta: ElementMeta(z: OrderKey("a0"), stamp: h1, chunk: "c"))
    text.meta.removed = true
    var edited = ElementState(element: .text(TextElement(id: tid, frame: .zero, text: "ab")), meta: text.meta)
    edited.meta.removed = false; edited.meta.ts = h2
    #expect(text.joined(edited).isLive)          // a newer text edit brings it back
}

@Test func pageStateJoinLaws() {
    for seed in 0..<300 as Range<UInt64> {
        var r = SplitMix64(seed: seed)
        let id = UUID()
        let size = Writes([PageSize.a4, .letter, PageSize(width: 1, height: 2), PageSize(width: 3, height: 3)], &r)
        let paper = Writes([PaperStyle.blank, .lined, PaperStyle(pattern: .cornell), PaperStyle(pattern: .music)], &r)
        let bookmark: Writes<String?> = Writes([nil, "Ch 1", "", "Ch 2"], &r)
        let order = Writes(["a0", "a1", "Zz", "a0V"].map(OrderKey.init), &r)
        let trash: Writes<Date?> = Writes([nil, Date(timeIntervalSinceReferenceDate: 5), nil, Date(timeIntervalSinceReferenceDate: 9)], &r)
        let contents = (0..<4).map { _ in Stamp(millis: UInt64.random(in: 1...1_000_000, using: &r), counter: 1, replica: 3) }
        let tagIDs = (0..<3).map { _ in UUID() }, linkIDs = (0..<2).map { _ in UUID() }
        let tagWrites = tagIDs.map { _ in Writes([true, false, true, false], &r) }
        let linkWrites = linkIDs.map { id in
            Writes<PageLink?>([PageLink(id: id, rect: .zero, target: LinkTarget(notebookID: tagIDs[0])), nil,
                               PageLink(id: id, rect: CGRect(x: 1, y: 1, width: 2, height: 2), target: LinkTarget(notebookID: tagIDs[1], pageID: id)), nil], &r)
        }
        let gen = { (rng: inout SplitMix64) -> PageState in
            var info = PageInfo(id: id, createdAt: date(&rng))
            info.modifiedAt = date(&rng)
            var m = PageMeta(order: OrderKey("a0"), stamp: .zero)
            (info.size, m.sizeS) = size.pick(&rng)
            (info.paper, m.paperS) = paper.pick(&rng)
            (m.order, m.os) = order.pick(&rng)
            (m.trashedAt, m.trs) = trash.pick(&rng)
            m.content = contents.randomElement(using: &rng)!
            if Bool.random(using: &rng) { (info.bookmark, m.bookmarkS) = bookmark.pick(&rng) }
            // Well-formed states only (sync rule M5): info is derived from the on members.
            for (i, t) in tagIDs.enumerated() where Bool.random(using: &rng) {
                let (on, s) = tagWrites[i].pick(&rng)
                m.tags[t] = Member(on: on, s: s)
                if on { info.tagIDs.insert(t) }
            }
            for (i, l) in linkIDs.enumerated() where Bool.random(using: &rng) {
                let (link, s) = linkWrites[i].pick(&rng)
                m.links[l] = Member(on: link != nil, s: s)
                if let link { info.links.append(link) }
            }
            info.links.sort { UUID.precedes($0.id, $1.id) }
            return PageState(info: info, meta: m)
        }
        laws(seed, gen) { $0.joined($1) }
        var rng = SplitMix64(seed: seed &+ 7)
        let j = gen(&rng).joined(gen(&rng)).joined(gen(&rng))
        #expect(j.info.tagIDs == Set(j.meta.tags.filter(\.value.on).keys), "M5 tags, seed \(seed)")
        #expect(j.info.links.map(\.id) == j.meta.links.filter(\.value.on).keys.sorted(by: UUID.precedes), "M5 links, seed \(seed)")
        #expect(j == j.derivingAnnotations(), "seed \(seed)")
    }
}

@Test func notebookStateJoinLaws() {
    let id = UUID(), members = (0..<3).map { _ in UUID() }
    for seed in 0..<300 as Range<UInt64> {
        var r = SplitMix64(seed: seed)
        let title = Writes(["A", "B", "C", "D"], &r)
        let cover = Writes([ColorRGBA.black, .white, .ruleBlue, .highlighterYellow], &r)
        let fav = Writes([true, false, true, false], &r)
        let trash: Writes<Date?> = Writes([nil, Date(timeIntervalSinceReferenceDate: 1), Date(timeIntervalSinceReferenceDate: 2), nil], &r)
        let member = members.map { _ in Writes([true, false, true, false], &r) }
        laws(seed, { rng in
            var stamps: [String: Stamp] = [:]
            let (t, ts) = title.pick(&rng), (c, cs) = cover.pick(&rng), (f, fs) = fav.pick(&rng), (d, ds) = trash.pick(&rng)
            stamps["title"] = ts; stamps["cover"] = cs; stamps["favorite"] = fs; stamps["trash"] = ds
            var folders: [UUID: Member] = [:], tags: [UUID: Member] = [:]
            for (i, m) in members.enumerated() where Bool.random(using: &rng) {
                let (on, s) = member[i].pick(&rng)
                folders[m] = Member(on: on, s: s)
                if Bool.random(using: &rng) { tags[m] = Member(on: on, s: s) }
            }
            return NotebookState(id: id, createdAt: date(&rng), title: t, coverColor: c, defaultPageSize: .a4, defaultPaper: .blank,
                                 isFavorite: f, trashedAt: d, stamps: stamps, folders: folders, tags: tags)
        }) { $0.joined($1) }
    }
}

@Test func folderAndTagJoinLaws() {
    let fid = UUID(), tid = UUID(), parents: [UUID?] = [nil, UUID(), UUID(), nil]
    for seed in 0..<300 as Range<UInt64> {
        var r = SplitMix64(seed: seed)
        let name = Writes(["a", "b", "c", "d"], &r)
        let parent = Writes(parents, &r)
        let deleted: Writes<Date?> = Writes([nil, Date(timeIntervalSinceReferenceDate: 3), nil, Date(timeIntervalSinceReferenceDate: 4)], &r)
        let color: Writes<ColorRGBA?> = Writes([nil, .black, .white, nil], &r)
        let symbol: Writes<String?> = Writes([nil, "star", "book.closed", "flask"], &r)
        laws(seed, { rng in
            var f = Folder(id: fid, name: "", createdAt: date(&rng))
            var stamps: [String: Stamp] = [:]
            (f.name, stamps["name"]) = name.pick(&rng)
            (f.parentID, stamps["parent"]) = parent.pick(&rng)
            (f.deletedAt, stamps["deleted"]) = deleted.pick(&rng)
            (f.color, stamps["color"]) = color.pick(&rng)
            (f.symbol, stamps["symbol"]) = symbol.pick(&rng)
            return LibraryItemState(item: f, stamps: stamps)
        }) { $0.joined($1) }
        laws(seed, { rng in
            var t = Tag(id: tid, name: "")
            var stamps: [String: Stamp] = [:]
            (t.name, stamps["name"]) = name.pick(&rng)
            (t.color, stamps["color"]) = color.pick(&rng)
            (t.deletedAt, stamps["deleted"]) = deleted.pick(&rng)
            return LibraryItemState(item: t, stamps: stamps)
        }) { $0.joined($1) }
    }
}

@Test func notebookLivenessIsDerived() {
    let t = Stamp(millis: 10, counter: 0, replica: 1), newer = Stamp(millis: 11, counter: 0, replica: 1)
    var m = NotebookSyncMeta(stamps: ["trash": t, "title": t, "favorite": newer], trashedAt: .now, folders: [UUID(): Member(on: true, s: newer)],
                             tags: [:], pages: [UUID(): PageMeta(order: OrderKey("a0"), stamp: t)], trashedPages: [])
    #expect(!m.isLive)   // favourite and membership never revive
    m.pages[UUID()] = PageMeta(order: OrderKey("a1"), stamp: newer)
    #expect(m.isLive)    // newer page content does
}

@Test func smartFolderAndPurgeJoinLaws() {
    let sid = UUID(), nid = UUID(), pages = (0..<3).map { _ in UUID() }
    let queries = [LibraryQuery(rules: []), LibraryQuery(rules: [.favorite(true)]), LibraryQuery(rules: [.hasPDF(false)]),
                   LibraryQuery(rules: [.unknown(.object(["type": .string("future"), "x": .int(1)]))])]
    for seed in 0..<300 as Range<UInt64> {
        var r = SplitMix64(seed: seed)
        let name = Writes(["a", "b", "c", "d"], &r)
        let query = Writes(queries, &r)
        let deleted: Writes<Date?> = Writes([nil, Date(timeIntervalSinceReferenceDate: 3), nil, Date(timeIntervalSinceReferenceDate: 4)], &r)
        laws(seed, { rng in
            var f = SmartFolder(id: sid, name: "", query: LibraryQuery(rules: []), createdAt: date(&rng))
            f.modifiedAt = date(&rng)
            var stamps: [String: Stamp] = [:]
            (f.name, stamps["name"]) = name.pick(&rng)
            (f.query, stamps["query"]) = query.pick(&rng)
            (f.deletedAt, stamps["deleted"]) = deleted.pick(&rng)
            return LibraryItemState(item: f, stamps: stamps)
        }) { $0.joined($1) }
        // Whole-value register: ties (a shared migration-like stamp) on different values must still be lawful.
        let purges = Writes((0..<4).map { i in
            pages.prefix(i).reduce(into: [String: [Stamp]]()) { $0["page/\($1.uuidString)"] = [Stamp(millis: UInt64(i), counter: 0, replica: 1)] }
        }, &r)
        laws(seed, { rng in
            let (seen, s) = purges.pick(&rng)
            return PurgeState(id: nid, purgedAt: date(&rng), s: s, seen: seen)
        }) { $0.joined($1) }
    }
}
