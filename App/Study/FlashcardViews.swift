import MarginCore
import SwiftUI

/// Cards from highlights: one editable card per highlight on the page (or in the lasso selection).
struct MakeCardsSheet: View {
    let session: AppSession
    let document: NotebookDocument
    let pageID: UUID
    /// Only these highlighter strokes (lasso); nil = every highlight on the page.
    let strokeIDs: Set<UUID>?
    @Environment(\.dismiss) private var dismiss
    private struct Draft: Identifiable { let id = UUID(); var front: String; var back = ""; var keep = true; let source: CardSource }
    @State private var drafts: [Draft]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let drafts, drafts.isEmpty {
                    WSEmpty(symbol: "highlighter", title: "No highlighted text", message: "Use the highlighter over typed or handwritten words, then try again. New handwriting can take a moment to be read.").frame(maxHeight: .infinity)
                } else if drafts != nil {
                    Form {
                        Section {
                            ForEach(Binding(get: { self.drafts ?? [] }, set: { self.drafts = $0 })) { $draft in
                                VStack(alignment: .leading, spacing: 8) {
                                    Toggle("Make this card", isOn: $draft.keep).mText(.caption).accessibilityLabel("Make card: \(draft.front)").accessibilityIdentifier("keepCard")
                                    TextField("Front", text: $draft.front, axis: .vertical).mText(.headline).accessibilityIdentifier("cardFrontField")
                                    TextField("Back (answer, optional)", text: $draft.back, axis: .vertical).accessibilityIdentifier("cardBackField")
                                }.opacity(draft.keep ? 1 : 0.45).padding(.vertical, 4)
                            }
                        } footer: { Text("Each highlight becomes a card. Edit the front and add an answer on the back.") }
                    }
                } else { ProgressView("Reading highlights…") }
            }
            .mSheetPage().navigationTitle("Make Flashcards")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    let count = (drafts ?? []).filter { $0.keep && !$0.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
                    if drafts?.isEmpty == false {
                        Button(count == 0 ? "Add Cards" : count == 1 ? "Add 1 Card" : "Add \(count) Cards") { add() }.disabled(count == 0).accessibilityIdentifier("addCardsButton")
                    }
                }
            }
            .messageAlert("Cards couldn't be added", message: $error)
        }
        .macSheetFrame(minWidth: 360, minHeight: 360)
        .task { await load() }
    }

    private func load() async {
        do {
            // Words come from the search index, which can be a while behind the ink: save and catch up first.
            _ = try await session.shared.editor(for: document.notebook.id).saveNow()
            _ = await session.shared.search.currentIndex(session.library)
            guard !Task.isCancelled else { return }
            let content = try await document.loadContent(for: pageID)
            let words = await session.shared.search.words(notebookID: document.notebook.id, pageID: pageID)
            let elements = strokeIDs.map { ids in content.elements.filter { if case .stroke(let s) = $0 { ids.contains(s.id) } else { true } } } ?? content.elements
            drafts = HighlightCards.candidates(pageID: pageID, elements: elements, words: words).map { Draft(front: $0.text, source: $0.source) }
        } catch { self.error = error.localizedDescription; drafts = [] }
    }

    private func add() {
        let cards = (drafts ?? []).filter(\.keep).compactMap { d -> Card? in
            let front = d.front.trimmingCharacters(in: .whitespacesAndNewlines)
            return front.isEmpty ? nil : Card(front: front, back: d.back.trimmingCharacters(in: .whitespacesAndNewlines), source: d.source)
        }
        do {
            try session.library.addCards(cards, to: document.notebook.id)
            session.shared.studyRevision += 1
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// One notebook's deck: due count, Study Now, every card with edit and delete.
struct StudyDeckView: View {
    let session: AppSession
    let notebookID: UUID
    /// Close this screen and show the card's highlight on its page.
    let showOnPage: (CardSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [CardState] = []
    @State private var editing: Card?
    @State private var studying = false
    @State private var error: String?
    private var library: LibraryStore { session.library }
    private var dueCount: Int { Scheduler.due(cards, now: .now).count }

    var body: some View {
        NavigationStack {
            Group {
                if cards.isEmpty {
                    WSEmpty(symbol: "rectangle.on.rectangle.angled", title: "No flashcards yet", message: "Highlight words on a page, then choose Make Flashcards from the page menu or the selection menu.").frame(maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                Text(dueCount == 0 ? "Nothing due" : dueCount == 1 ? "1 card due" : "\(dueCount) cards due").mText(.headline)
                                    .accessibilityIdentifier("dueCount")
                                Spacer()
                                Button("Study Now") { studying = true }.buttonStyle(.mPrimary)
                                    .disabled(dueCount == 0).accessibilityIdentifier("studyNowButton")
                            }
                        }
                        Section(cards.count == 1 ? "1 card" : "\(cards.count) cards") {
                            ForEach(cards, id: \.card.id) { state in
                                Button { editing = state.card } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(state.card.front).mText(.body).foregroundStyle(DS.token.textPrimary)
                                        if !state.card.back.isEmpty { Text(state.card.back).mText(.callout).foregroundStyle(DS.token.textSecondary) }
                                        Text(state.review.due <= .now ? "Due now" : "Due in \(StudyFormat.interval(from: .now, to: state.review.due))")
                                            .mText(.caption).foregroundStyle(state.review.due <= .now ? Color.accentColor : .secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                    .accessibilityHint("Edit card")
                                    .contextMenu {
                                        Button("Edit", systemImage: "pencil") { editing = state.card }.contextMenuIcon()
                                        if let source = state.card.source { Button("Show on Page", systemImage: "doc.text.magnifyingglass") { showOnPage(source) }.contextMenuIcon() }
                                        Button("Delete", systemImage: "trash", role: .destructive) { delete(state.card.id) }.contextMenuIcon(destructive: true)
                                    }
                                    .swipeActions { Button("Delete", role: .destructive) { delete(state.card.id) } }
                            }
                        }
                    }
                }
            }
            .mSheetPage().navigationTitle("Flashcards")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("deckDone") } }
            .navigationDestination(isPresented: $studying) {
                ReviewSessionView(session: session, notebookID: notebookID, showOnPage: showOnPage)
            }
            .sheet(item: $editing) { card in CardEditor(card: card) { save($0) }.windowSheet() }
            .messageAlert("Something went wrong", message: $error)
        }
        .macSheetFrame(minWidth: 380, minHeight: 440)
        .onAppear(perform: reload)
        .onChange(of: studying) { _, open in if !open { reload() } }
    }

    private func reload() {
        do { cards = try library.cards(in: notebookID) } catch { self.error = error.localizedDescription }
    }
    private func delete(_ id: UUID) {
        do { try library.deleteCard(id, in: notebookID); session.shared.studyRevision += 1 } catch { self.error = error.localizedDescription }
        reload()
    }
    private func save(_ card: Card) {
        do { try library.updateCard(card, in: notebookID) } catch { self.error = error.localizedDescription }
        reload()
    }
}

private struct CardEditor: View {
    @State var card: Card
    let save: (Card) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Front") { TextField("Front", text: $card.front, axis: .vertical).accessibilityIdentifier("editCardFront") }
                Section("Back") { TextField("Answer", text: $card.back, axis: .vertical).accessibilityIdentifier("editCardBack") }
            }
            .mSheetPage().navigationTitle("Edit Card")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(card); dismiss() }.disabled(card.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.macSheetFrame(minWidth: 340, minHeight: 300)
    }
}

/// Review: front, tap to see the back, then Again / Hard / Good / Easy with the next interval on each button.
struct ReviewSessionView: View {
    let session: AppSession
    let notebookID: UUID
    let showOnPage: (CardSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [CardState]?
    @State private var index = 0
    @State private var revealed = false
    @State private var counts: [Grade: Int] = [:]
    @State private var error: String?
    /// After grading, the grade buttons go away; VoiceOver moves to the next card instead of getting lost.
    @AccessibilityFocusState private var cardFocused: Bool

    var body: some View {
        Group {
            if let queue {
                if queue.isEmpty {
                    WSEmpty(symbol: "checkmark.circle", title: "Nothing to study right now", message: "Cards come back when they're due. Check again later.").frame(maxHeight: .infinity)
                } else if index < queue.count {
                    card(queue[index], number: index + 1, of: queue.count)
                } else { summary(total: queue.count) }
            } else { ProgressView() }
        }
        .mSheetPage().navigationTitle("Study")
        .onAppear {
            guard queue == nil else { return }
            do { queue = try session.library.dueCards(in: notebookID) } catch { self.error = error.localizedDescription; queue = [] }
        }
        .messageAlert("Your answer couldn't be saved", message: $error)
    }

    private func card(_ state: CardState, number: Int, of total: Int) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("Card \(number) of \(total)").mText(.caption).foregroundStyle(DS.token.textSecondary).accessibilityIdentifier("reviewProgress")
                Button {
                    if !revealed { AccessibilityNotification.Announcement("Answer: \(state.card.back.isEmpty ? "none" : state.card.back). Choose how well you knew it.").post() }
                    revealed = true
                } label: {
                    VStack(spacing: 16) {
                        Text(state.card.front).mText(.titleMedium).multilineTextAlignment(.center)
                            .accessibilityIdentifier("reviewFront")
                        if revealed {
                            Divider()
                            Text(state.card.back.isEmpty ? "No answer on this card." : state.card.back).mText(.headlineSmall)
                                .foregroundStyle(state.card.back.isEmpty ? .secondary : .primary).multilineTextAlignment(.center)
                                .accessibilityIdentifier("reviewBack")
                        } else {
                            Text("Tap to show the answer").mText(.callout).foregroundStyle(DS.token.textSecondary)
                        }
                    }
                    .frame(maxWidth: 560).frame(minHeight: 200).padding(24)
                    .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DS.token.borderSubtle))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)   // not disabled once shown: that would dim the card
                    .accessibilityLabel(revealed ? "\(state.card.front). Answer: \(state.card.back.isEmpty ? "none" : state.card.back)" : "\(state.card.front). Show answer")
                    .accessibilityIdentifier("showAnswerButton")
                    .accessibilityFocused($cardFocused)
                if revealed { grades(state) }
                if let source = state.card.source {
                    Button("Show on Page", systemImage: "doc.text.magnifyingglass") { showOnPage(source) }.accessibilityIdentifier("showOnPageButton")
                }
            }.padding(20).frame(maxWidth: .infinity)
        }
    }

    private func grades(_ state: CardState) -> some View {
        let now = Date.now
        // One row; two rows of two at large text sizes or narrow widths; one column at the largest sizes on iPhone.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { gradeButtons(state, now: now, grades: Grade.allCases) }
            VStack(spacing: 10) {
                HStack(spacing: 10) { gradeButtons(state, now: now, grades: [.again, .hard]) }
                HStack(spacing: 10) { gradeButtons(state, now: now, grades: [.good, .easy]) }
            }
            VStack(spacing: 10) { gradeButtons(state, now: now, grades: Grade.allCases) }
        }.frame(maxWidth: 560)
    }

    private func gradeButtons(_ state: CardState, now: Date, grades: [Grade]) -> some View {
        ForEach(grades, id: \.self) { grade in
            let next = StudyFormat.interval(from: now, to: Scheduler.review(state.review, grade: grade, now: now).due)
            Button { answer(state, grade) } label: {
                VStack(spacing: 2) {
                    Text(grade.title).mText(.headline).lineLimit(1).fixedSize()
                    Text(next).mText(.caption).monospacedDigit().lineLimit(1).fixedSize()
                }.frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.bordered).tint(grade.tint)
                .accessibilityLabel(grade.title).accessibilityValue("Next in \(next)").accessibilityIdentifier("grade_\(grade.rawValue)")
        }
    }

    private func answer(_ state: CardState, _ grade: Grade) {
        do {
            try session.library.review(state.card.id, grade: grade, in: notebookID)
            session.shared.studyRevision += 1
            counts[grade, default: 0] += 1
            revealed = false
            index += 1
            cardFocused = true
        } catch { self.error = error.localizedDescription }
    }

    private func summary(total: Int) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 52)).foregroundStyle(.green).accessibilityHidden(true)
            Text("All done").mText(.titleLarge)
            Text(total == 1 ? "You studied 1 card." : "You studied \(total) cards.")
            Text(Grade.allCases.map { "\($0.title): \(counts[$0] ?? 0)" }.joined(separator: "  ·  "))
                .mText(.callout).foregroundStyle(DS.token.textSecondary).accessibilityIdentifier("reviewSummary")
            Button("Done") { dismiss() }.buttonStyle(.mPrimary).accessibilityIdentifier("reviewDoneButton")
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension Grade {
    var title: String { rawValue.capitalized }
    var tint: Color {
        switch self { case .again: .red; case .hard: .orange; case .good: .green; case .easy: .blue }
    }
}
