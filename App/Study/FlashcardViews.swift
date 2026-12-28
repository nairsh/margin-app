import MarginCore
import SwiftUI

/// Cards from highlights: one editable card per highlight on the page (or in the lasso selection). A page without
/// highlights offers its lines of text instead, none of them chosen yet.
struct MakeCardsSheet: View {
    let session: AppSession
    let document: NotebookDocument
    let pageID: UUID
    /// Only these highlighter strokes (lasso); nil = every highlight on the page.
    let strokeIDs: Set<UUID>?
    @Environment(\.dismiss) private var dismiss
    private struct Draft: Identifiable {
        let id = UUID(); let highlight: String; var front: String; var back = ""; var keep = true; let source: CardSource
        var isEdited: Bool { front != highlight || !back.isEmpty }
    }
    @State private var drafts: [Draft]?
    /// The drafts are the page's own lines, not highlights.
    @State private var fromText = false
    @State private var error: String?
    private var keptCount: Int { (drafts ?? []).filter { $0.keep && !$0.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count }

    private var confirmTitle: String { keptCount == 0 ? "Add Cards" : keptCount == 1 ? "Add 1 Card" : "Add \(keptCount) Cards" }
    private var confirmAction: (() -> Void)? {
        guard let drafts, !drafts.isEmpty else { return nil }
        return { add() }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let drafts, drafts.isEmpty {
                    WSEmpty(symbol: "highlighter", title: "No text found", message: "Write, type or highlight something on the page, then try again. New handwriting can take a moment to be read.").frame(maxHeight: .infinity)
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
                        } header: {
                            if fromText { Text("Nothing is highlighted here, so these are the page's lines. Turn on the ones to learn.").textCase(nil).accessibilityIdentifier("cardsFromText") }
                        } footer: {
                            Text(fromText ? "Edit the front and add an answer on the back." : "Each highlight becomes a card. Edit the front and add an answer on the back.")
                        }
                    }
                } else { ProgressView("Reading the page…") }
            }
            .mSheetPage("Make Flashcards", cancel: { dismiss() },
                        confirmTitle: confirmTitle, confirmDisabled: keptCount == 0, confirm: confirmAction, confirmIdentifier: "addCardsButton")
            .messageAlert("Cards couldn't be added", message: $error)
        }
        .macSheetFrame(minWidth: 360, minHeight: 360)
        // Typed answers don't go with a swipe; Cancel still closes it.
        .interactiveDismissDisabled(drafts?.contains(where: \.isEdited) == true)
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
            let highlights = HighlightCards.candidates(pageID: pageID, elements: elements, words: words)
            fromText = highlights.isEmpty && strokeIDs == nil
            let found = fromText ? PageTextCards.candidates(pageID: pageID, elements: elements, words: words) : highlights
            drafts = found.map { Draft(highlight: $0.text, front: $0.text, keep: !fromText, source: $0.source) }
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

/// One notebook's deck: due count, Study Now or Practice All Cards, new cards, every card with edit and delete.
struct StudyDeckView: View {
    let session: AppSession
    let notebookID: UUID
    /// The page being read, for cards made from it; nil in the library.
    var page: (document: NotebookDocument, id: UUID)?
    /// Close this screen and show the card's highlight on its page.
    let showOnPage: (CardSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [CardState] = []
    @State private var editing: Card?
    @State private var adding = false
    @State private var making = false
    @State private var studying = false
    /// Fixed when the review opens: a card that comes due meanwhile doesn't change it.
    @State private var practicing = false
    @State private var error: String?
    private var library: LibraryStore { session.library }
    private var dueCount: Int { Scheduler.due(cards, now: .now).count }

    var body: some View {
        NavigationStack {
            Group {
                if cards.isEmpty {
                    VStack(spacing: 0) {
                        WSEmpty(symbol: "rectangle.on.rectangle.angled", title: "No flashcards yet",
                                message: page == nil ? "Write a card here. To make cards from your notes, open the document and choose Flashcards there."
                                    : "Write a card, or make cards from the words on this page.")
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { newCardButtons }
                            VStack(spacing: 12) { newCardButtons }
                        }
                    }.frame(maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack {
                                Text(dueCount == 0 ? "Nothing due" : dueCount == 1 ? "1 card due" : "\(dueCount) cards due").mText(.headline)
                                    .accessibilityIdentifier("dueCount")
                                Spacer()
                                Button(dueCount == 0 ? "Practice All Cards" : "Study Now") { practicing = dueCount == 0; studying = true }.buttonStyle(.mPrimary)
                                    .accessibilityIdentifier(dueCount == 0 ? "practiceAllButton" : "studyNowButton")
                            }
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { newCardButtons; Spacer(minLength: 0) }
                                VStack(alignment: .leading, spacing: 12) { newCardButtons }
                            }
                        }
                        Section(cards.count == 1 ? "1 card" : "\(cards.count) cards") {
                            ForEach(cards, id: \.card.id) { state in
                                HStack(spacing: 8) {
                                    Button { editing = state.card } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(state.card.front).mText(.body).foregroundStyle(DS.token.textPrimary)
                                            if !state.card.back.isEmpty { Text(state.card.back).mText(.callout).foregroundStyle(DS.token.textSecondary) }
                                            Text(state.review.due <= .now ? "Due now" : "Due in \(StudyFormat.interval(from: .now, to: state.review.due))")
                                                .mText(.caption).foregroundStyle(state.review.due <= .now ? Color.accentColor : .secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                        .accessibilityHint("Edit card")
                                    MMenu { cardMenu(state) } label: {
                                        Image(systemName: "ellipsis.circle").foregroundStyle(DS.token.textSecondary).tapTarget()
                                    }
                                    .buttonStyle(.plain).accessibilityLabel("More for \(state.card.front)").accessibilityIdentifier("cardMenuButton")
                                }
                                    .contextMenu { cardMenu(state) }
                                    .swipeActions { Button("Delete", role: .destructive) { delete(state.card.id) } }
                            }
                        }
                    }
                }
            }
            .mSheetPage("Flashcards", confirm: { dismiss() }, confirmIdentifier: "deckDone")
            .navigationDestination(isPresented: $studying) {
                ReviewSessionView(session: session, notebookID: notebookID, practice: practicing, showOnPage: showOnPage) { dismiss() }
            }
            .sheet(item: $editing) { card in CardEditor(title: "Edit Card", card: card) { try save($0) }.windowSheet() }
            .sheet(isPresented: $adding) { CardEditor(title: "New Card", card: Card(front: "")) { try add($0) }.windowSheet() }
            .sheet(isPresented: $making, onDismiss: reload) {
                if let page { MakeCardsSheet(session: session, document: page.document, pageID: page.id, strokeIDs: nil).windowSheet() }
            }
            .messageAlert("Something went wrong", message: $error)
        }
        .macSheetFrame(minWidth: 380, minHeight: 440)
        .onAppear(perform: reload)
        .onChange(of: studying) { _, open in if !open { reload() } }
    }

    private func reload() {
        do { cards = try library.cards(in: notebookID) } catch { self.error = error.localizedDescription }
    }
    @ViewBuilder private var newCardButtons: some View {
        Button("Add Card", systemImage: "plus") { adding = true }.buttonStyle(.mSecondary).accessibilityIdentifier("addCardButton")
        if page != nil {
            Button("Make from This Page", systemImage: "doc.text") { making = true }.buttonStyle(.mSecondary).accessibilityIdentifier("deckMakeCardsButton")
        }
    }
    @ViewBuilder private func cardMenu(_ state: CardState) -> some View {
        Button("Edit", systemImage: "pencil") { editing = state.card }.contextMenuIcon()
        if let source = state.card.source { Button("Show on Page", systemImage: "doc.text.magnifyingglass") { showOnPage(source) }.contextMenuIcon() }
        Button("Delete", systemImage: "trash", role: .destructive) { delete(state.card.id) }.contextMenuIcon(destructive: true)
    }
    private func add(_ card: Card) throws {
        try library.addCards([card], to: notebookID)
        session.shared.studyRevision += 1
        reload()
    }
    private func delete(_ id: UUID) {
        do { try library.deleteCard(id, in: notebookID); session.shared.studyRevision += 1 } catch { self.error = error.localizedDescription }
        reload()
    }
    private func save(_ card: Card) throws {
        try library.updateCard(card, in: notebookID)
        reload()
    }
}

private struct CardEditor: View {
    let title: String
    @State var card: Card
    let save: (Card) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var original: Card?
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Front") { TextField("Front", text: $card.front, axis: .vertical).accessibilityIdentifier("editCardFront") }
                Section("Back") { TextField("Answer", text: $card.back, axis: .vertical).accessibilityIdentifier("editCardBack") }
            }
            .mSheetPage(title, cancel: { dismiss() }, confirmTitle: "Save",
                        confirmDisabled: card.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        confirm: {
                            // A failed save keeps the editor open: closing it would throw the words away.
                            do { try save(card); dismiss() } catch { self.error = error.localizedDescription }
                        }, confirmIdentifier: "saveCardButton")
            .messageAlert("The card couldn't be saved", message: $error)
        }.macSheetFrame(minWidth: 340, minHeight: 300)
            .onAppear { if original == nil { original = card } }
            .interactiveDismissDisabled(original != nil && card != original)
    }
}

/// Review: front, tap to see the back, then Again / Hard / Good / Easy with the next interval on each button.
/// Practice goes through every card, hardest first, and leaves their dates alone: "Again" brings a card back at the end.
struct ReviewSessionView: View {
    let session: AppSession
    let notebookID: UUID
    var practice = false
    let showOnPage: (CardSource) -> Void
    /// Closes the whole deck: "Done" after the last card.
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [CardState]?
    @State private var index = 0
    /// The place in the queue of the card whose answer shows. Not a yes or no: the card that slides away keeps its answer.
    @State private var revealed: Int?
    @State private var counts: [Grade: Int] = [:]
    @State private var error: String?
    /// After grading, the grade buttons go away; VoiceOver moves to the next card instead of getting lost.
    @AccessibilityFocusState private var cardFocused: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    private var largeText: Bool { typeSize.isAccessibilitySize }

    private var finished: Bool { queue.map { !$0.isEmpty && index >= $0.count } ?? false }

    var body: some View {
        Group {
            if let queue {
                if queue.isEmpty {
                    WSEmpty(symbol: "checkmark.circle", title: "Nothing to study right now", message: "Cards come back when they're due. Check again later.").frame(maxHeight: .infinity)
                } else if index < queue.count {
                    study(queue[index], number: index + 1, of: queue.count)
                } else { summary }
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mSheetPage(practice ? "Practice" : "Study", cancelTitle: "Back", cancel: finished ? nil : { dismiss() }, cancelIdentifier: "studyBackButton")
        .onAppear {
            guard queue == nil else { return }
            do {
                queue = practice ? Scheduler.practice(try session.library.cards(in: notebookID)) : try session.library.dueCards(in: notebookID)
            } catch { self.error = error.localizedDescription; queue = [] }
        }
        .messageAlert("Your answer couldn't be saved", message: $error)
    }

    /// The card scrolls (at the largest text sizes everything does); what is under it has its place from the start, so nothing moves when the answer shows.
    private func study(_ state: CardState, number: Int, of total: Int) -> some View {
        let shown = revealed == number
        return VStack(spacing: 14) {
            Text("Card \(number) of \(total)").mText(.caption).foregroundStyle(DS.token.textSecondary).accessibilityIdentifier("reviewProgress")
            ZStack {
                if largeText {
                    // The buttons alone fill half the sheet: everything scrolls, so the answer isn't squeezed out of sight.
                    ScrollView {
                        VStack(spacing: 14) {
                            card(state, number: number).padding(.horizontal, 20)
                            underCard(state, shown: shown)
                        }
                    }
                    .id(number)
                } else {
                    ScrollView { card(state, number: number).padding(.horizontal, 20) }
                        .scrollBounceBehavior(.basedOnSize)
                        .id(number)
                        .transition(.asymmetric(insertion: DS.motion.slide(.trailing), removal: DS.motion.slide(.leading)))
                }
            }
            if !largeText { underCard(state, shown: shown) }
        }
        .padding(.vertical, 16)
    }

    private func underCard(_ state: CardState, shown: Bool) -> some View {
        VStack(spacing: 14) {
            Group { if practice { practiceButtons(state) } else { grades(state) } }
                .frame(maxWidth: 560).padding(.horizontal, 20)
                .opacity(shown ? 1 : 0).disabled(!shown).accessibilityHidden(!shown)
            Button("Show on Page", systemImage: "doc.text.magnifyingglass") { if let source = state.card.source { showOnPage(source) } }
                .buttonStyle(.mPlain).accessibilityIdentifier("showOnPageButton")
                .opacity(state.card.source == nil ? 0 : 1).disabled(state.card.source == nil).accessibilityHidden(state.card.source == nil)
        }
    }

    private func card(_ state: CardState, number: Int) -> some View {
        let shown = revealed == number, back = state.card.back
        return Button {
            if !shown { AccessibilityNotification.Announcement("Answer: \(back.isEmpty ? "none" : back). Choose how well you knew it.").post() }
            revealed = number
        } label: {
            VStack(spacing: 16) {
                Text(state.card.front).mText(.titleMedium).multilineTextAlignment(.center)
                    .accessibilityIdentifier("reviewFront")
                Divider().opacity(shown ? 1 : 0)
                // Laid out from the start, so the front stays where it is when the answer shows.
                ZStack(alignment: .top) {
                    Text(back.isEmpty ? "No answer on this card." : back).mText(.headlineSmall)
                        .foregroundStyle(back.isEmpty ? .secondary : .primary)
                        .opacity(shown ? 1 : 0).accessibilityHidden(!shown)
                        .accessibilityIdentifier("reviewBack")
                    Text("Tap to show the answer").mText(.callout).foregroundStyle(DS.token.textSecondary)
                        .opacity(shown ? 0 : 1).accessibilityHidden(shown)
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 560).frame(minHeight: 200).padding(24)
            .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DS.token.borderSubtle))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)   // not disabled once shown: that would dim the card
            .accessibilityLabel(shown ? "\(state.card.front). Answer: \(back.isEmpty ? "none" : back)" : "\(state.card.front). Show answer")
            .accessibilityIdentifier("showAnswerButton")
            .accessibilityFocused($cardFocused)
            .frame(maxWidth: .infinity)
    }

    private func practiceButtons(_ state: CardState) -> some View {
        HStack(spacing: 10) {
            answerButton("Again", detail: "At the end", tint: Grade.again.tint, identifier: "practice_again") { practiced(state, again: true) }
            answerButton("Got It", detail: "Next card", tint: Grade.good.tint, identifier: "practice_gotIt") { practiced(state, again: false) }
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
        }
    }

    private func gradeButtons(_ state: CardState, now: Date, grades: [Grade]) -> some View {
        ForEach(grades, id: \.self) { grade in
            let next = StudyFormat.interval(from: now, to: Scheduler.review(state.review, grade: grade, now: now).due)
            answerButton(grade.title, detail: next, tint: grade.tint, identifier: "grade_\(grade.rawValue)") { answer(state, grade) }
                .accessibilityValue("Next in \(next)")
        }
    }

    private func answerButton(_ title: String, detail: String, tint: Color, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title).mText(.headline).lineLimit(1).fixedSize()
                Text(detail).mText(.caption).monospacedDigit().lineLimit(1).fixedSize()
            }.frame(maxWidth: .infinity).padding(.vertical, 6)
        }.buttonStyle(.bordered).tint(tint)
            .accessibilityLabel(title).accessibilityIdentifier(identifier)
    }

    private func answer(_ state: CardState, _ grade: Grade) {
        do {
            try session.library.review(state.card.id, grade: grade, in: notebookID)
            session.shared.studyRevision += 1
            advance(grade)
        } catch { self.error = error.localizedDescription }
    }

    private func practiced(_ state: CardState, again: Bool) {
        if again { queue?.append(state) }
        advance(again ? .again : .good)
    }

    private func advance(_ grade: Grade) {
        counts[grade, default: 0] += 1
        withAnimation(DS.motion.standard) { index += 1 }
        cardFocused = true
    }

    private var summary: some View {
        let total = counts.values.reduce(0, +) - (practice ? counts[.again] ?? 0 : 0)
        let result = practice ? "Got it: \(counts[.good] ?? 0)  ·  Again: \(counts[.again] ?? 0)"
            : Grade.allCases.map { "\($0.title): \(counts[$0] ?? 0)" }.joined(separator: "  ·  ")
        return VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 52)).foregroundStyle(.green).accessibilityHidden(true)
            Text("All done").mText(.titleLarge)
            Text("You \(practice ? "practiced" : "studied") \(total == 1 ? "1 card" : "\(total) cards").")
            Text(result).mText(.callout).foregroundStyle(DS.token.textSecondary).accessibilityIdentifier("reviewSummary")
            if practice {
                Text("Practice doesn't change when your cards are due.").mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
            HStack(spacing: 12) {
                Button("Back to Cards") { dismiss() }.buttonStyle(.mSecondary).accessibilityIdentifier("reviewCardsButton")
                Button("Done", action: close).buttonStyle(.mPrimary).accessibilityIdentifier("reviewDoneButton")
            }
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension Grade {
    var title: String { rawValue.capitalized }
    var tint: Color {
        switch self { case .again: .red; case .hard: .orange; case .good: .green; case .easy: .blue }
    }
}
