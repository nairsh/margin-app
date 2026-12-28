import MarginCore
import SwiftUI

/// A Home section (Figma R2b "Customize Home"): shown or hidden, in the person's order.
enum HomeSection: String, CaseIterable, Identifiable {
    case favorites, recent, openTabs
    /// Every top-level folder. The saved name is from when the section was called "Pinned folders".
    case folders = "pinnedFolders"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .favorites: "Favorites"
        case .recent: "Recent"
        case .openTabs: "Open Tabs"
        case .folders: "Folders"
        }
    }
}

/// The saved Home layout: every section once, in order, each on or off. Stored as "+recent,-openTabs,…" so a section
/// added in a later version shows up (off) instead of being lost.
struct HomeLayout: Equatable {
    static let defaultValue = "+favorites,+pinnedFolders,+recent,-openTabs"
    var order: [HomeSection]
    var enabled: Set<HomeSection>

    init(_ stored: String) {
        (order, enabled) = ToggleList.decode(stored, all: HomeSection.allCases, defaultOn: [])
    }

    var stored: String { ToggleList.encode(order, enabled: enabled) }
    var shown: [HomeSection] { order.filter(enabled.contains) }
}

extension LibraryView {
    var homeLayout: HomeLayout { HomeLayout(homeSections) }

    /// The same on every page, so nothing shifts when a folder opens (Figma R2, R3: 32 pt).
    var homePageInsets: EdgeInsets? {
        #if os(iOS)
        let horizontal: CGFloat = compact ? 16 : usesAccessibleHome || workspaceSize == .compact ? 28 : 32
        return EdgeInsets(top: usesAccessibleHome ? 20 : 28, leading: horizontal, bottom: 28, trailing: horizontal)
        #else
        return nil
        #endif
    }

    private var usesAccessibleHome: Bool {
        #if os(iOS)
        typeMetrics.usesListLayout
        #else
        false
        #endif
    }

    /// Every live document, folders or not (Home's Favorites and Recent span the library), in the view options' order.
    var homeNotebooks: [NotebookSummary] {
        lists.notebooks(.all, in: session.library, sort: LibrarySort(stored: sort), newestFirst: newestFirst)
    }

    /// As many 180 pt cards as fit, 16 pt apart: the same columns as a folder page and the folder tiles (THE-151).
    var homeColumns: Int { max(2, Int((homeWidth + 16) / 196)) }

    var showsWelcome: Bool {
        let library = session.library
        return FirstLaunch.showsWelcome(documentCount: library.notebooks.count, folderCount: library.folders.count,
                                        damaged: library.isPartlyUnreadable)
    }

    /// Figma R2 `136:19572`: "Home" with the type filter and Customize, then the sections the person chose. A section
    /// shows one row of cards; when it is the only one, it fills the page.
    var homePage: some View {
        Group {
            if showsWelcome {
                welcomePage
            } else if usesAccessibleHome {
                accessibleHomePage
            } else {
                sectionsPage
            }
        }
    }

    // MARK: First launch (N15b)

    /// Figma N15b `136:44826`: "Welcome to Margin", New Notebook, two ways to bring notes in, and the "Tour of
    /// Margin" notebook. The frame's quick-create cards are one button now (THE-152). Shown while the library is empty;
    /// the first document or folder ends it.
    private var welcomePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Welcome to Margin").mText(.titleLarge).foregroundStyle(DS.token.textPrimary).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("firstLaunchTitle")
                Text("Everything you learn, in one place. Start with a blank notebook, or bring your notes with you.")
                    .mText(.callout).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minHeight: 44, alignment: .leading)
            Button("New Notebook", systemImage: "plus") { newNotebookAction() }
                .buttonStyle(.mPrimary).accessibilityIdentifier("quickCreateNotebook").padding(.top, 20)
            MSectionTitle(title: "Bring your notes with you").padding(.top, 32)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: homeWidth < 560 ? 1 : 2),
                      alignment: .leading, spacing: 12) {
                MImportSourceCard(symbol: "square.and.arrow.down", title: "From Goodnotes or Notability",
                                  message: "Export your notebooks there as PDFs, then choose them here. You can write on every page.") { importPDF = true }
                    .accessibilityIdentifier("importFromGoodNotes")
                MImportSourceCard(symbol: "doc.richtext", title: "PDFs",
                                  message: "Lecture slides, scripts, worksheets. Choose several at once: each becomes a document.") { importPDF = true }
                    .accessibilityIdentifier("importPDFs")
            }
            .padding(.top, 12)
            MSectionTitle(title: "Start here").padding(.top, 30)
            Button { session.openTour() } label: { MTourCard() }
                .buttonStyle(MPressStyle()).frame(width: 205).frame(minHeight: 206, alignment: .top).padding(.top, 12)
                .accessibilityIdentifier("tourCard")
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { homeWidth = $0 }
        .accessibilityElement(children: .contain).accessibilityIdentifier("firstLaunchWelcome")
    }

    private var showsGettingStarted: Bool {
        FirstLaunch.showsGettingStarted(documentCount: session.library.notebooks.count, closed: gettingStartedClosed)
    }

    /// The two things the welcome page offered, for as long as the library is new (UX-025).
    private var gettingStarted: some View {
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { Text("Get started").mText(.calloutMedium).fixedSize(); Spacer(minLength: 8); gettingStartedButtons }
                VStack(alignment: .leading, spacing: 0) { Text("Get started").mText(.calloutMedium); gettingStartedButtons }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            MToolButton(symbol: "xmark", label: "Close Get Started") {
                Prefs.gettingStartedClosed.save(true)
                gettingStartedClosed = true
            }
            .accessibilityIdentifier("gettingStartedClose")
        }
        .foregroundStyle(DS.token.textPrimary)
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 6)
        .wsCard(fill: DS.token.surfaceRaised)
        .accessibilityElement(children: .contain).accessibilityIdentifier("gettingStarted")
    }

    private var gettingStartedButtons: some View {
        let buttons = Group {
            Button(TourNotebook.title) { session.openTour() }.accessibilityIdentifier("gettingStartedTour")
            Button("Import from Goodnotes or Notability") { importPDF = true }.accessibilityIdentifier("gettingStartedImport")
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { buttons }
            VStack(alignment: .leading, spacing: 0) { buttons }   // large text
        }
        .buttonStyle(.mPlain)
    }

    #if os(iOS)
    // MARK: Pinned header (UX-106)

    /// Home and a folder keep their title and controls in reach however far down the page is. The Mac has its title bar.
    var headerPinned: Bool {
        pageScrolled && !usesAccessibleHome && !search.active && (shownFolder != nil || showsHome && !showsWelcome)
    }

    var pinnedHeader: some View {
        HStack(spacing: 6) {
            Text(title).mText(.headline).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("pinnedTitle")
            Spacer(minLength: 8)
            if selecting {
                selectionControls()
            } else {
                typeFilter
                // Only where the page has them. On a narrow page grid and list go into the Sort menu: nothing is left out.
                if shownFolder != nil || homeLayout.shown.last == .recent {
                    if pageWidth < 700 { pinnedSort(withViews: true) } else { pinnedSort(withViews: false); viewSwitch }
                }
                pinnedActions
            }
        }
        .padding(.horizontal, homePageInsets?.leading ?? 32).padding(.vertical, 6)
        .frame(minHeight: 52)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        // Before the background, which goes up under the banner: VoiceOver would find the header there and not Dismiss.
        .accessibilityElement(children: .contain).accessibilityIdentifier("pinnedHeader")
        .background(DS.token.surfaceWindow)
        .overlay(alignment: .bottom) { DS.token.borderSeparator.frame(height: 1) }
    }

    private func pinnedSort(withViews: Bool) -> some View {
        MMenu {
            librarySortMenuItems(sort: $sort, newestFirst: $newestFirst)
            if withViews {
                Divider()
                MMenuChoice(title: "Grid", symbol: "square.grid.2x2", chosen: !listMode) { listMode = false }.accessibilityIdentifier("gridViewButton")
                MMenuChoice(title: "List", symbol: "list.bullet", chosen: listMode) { listMode = true }.accessibilityIdentifier("listViewButton")
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .buttonStyle(MToolButtonStyle())
        .accessibilityLabel("Sort").accessibilityIdentifier("sortButton").accessibilityValue(LibrarySort(stored: sort).menuOrderItem.title)
    }

    @ViewBuilder private var pinnedActions: some View {
        if sidebarCollapsed(workspaceSize) && !compact {   // the bar above has Search and New in a narrow window
            MToolButton(symbol: "magnifyingglass", label: "Search") { startSearch() }.accessibilityIdentifier("pinnedSearchButton")
        }
        if !selectableDocs.isEmpty { selectToolButton() }
        if !compact { NewButton(iconOnly: true, filled: true, press: pressNew).accessibilityIdentifier(shownFolder == nil ? "homeNewButton" : "folderNewButton") }
    }
    #else
    var headerPinned: Bool { false }
    #endif

    private var sectionsPage: some View {
        let shown = homeLayout.shown
        return VStack(alignment: .leading, spacing: 28) {
            // M3 (`140:8995`): on the Mac the library title bar carries "Home", the type filter, Select and Sort; the
            // page's own header row (with Customize) would repeat them, so it is left out there.
            if !MPlatformMetrics.current.isMac {
                homeHeader.padding(.bottom, -8)   // 20 pt to the first section
            }
            if showsGettingStarted { gettingStarted }
            ForEach(shown) { section in homeSection(section, fills: shown.count == 1) }
            if session.library.notebooks.isEmpty {
                LibraryEmpty(library: session.library, title: "Room for your next idea", message: "Create a notebook with + New, or drop a PDF here.")
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { homeWidth = $0 }
    }

    var customizeHomeButton: some View {
        Button { customizingHome = true } label: {
            Text("Customize").mText(.calloutMedium).foregroundStyle(DS.token.textSecondary)
                .padding(.leading, 10).padding(.trailing, 12).frame(height: 36)
                .background(DS.token.controlActive, in: RoundedRectangle(cornerRadius: 9))
                .mContrastEdge(RoundedRectangle(cornerRadius: 9))
                .mHitOutset()
        }
        .buttonStyle(MPressStyle())
        .accessibilityIdentifier("customizeHomeButton")
        .popover(isPresented: $customizingHome, arrowEdge: .top) { customizeHome }
    }

    private var homeTitle: some View {
        Text("Home").mText(.titleLarge).foregroundStyle(DS.token.textPrimary)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("homeTitle")
    }

    private var homeHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                homeTitle
                Spacer(minLength: 12)
                homeHeaderActions
            }
            VStack(alignment: .leading, spacing: 8) {
                homeTitle
                homeHeaderActions
            }
            VStack(alignment: .leading, spacing: 8) {   // large text in a narrow window
                homeTitle
                ScrollView(.horizontal, showsIndicators: false) { homeHeaderActions }
            }
        }
        .frame(minHeight: 44)
    }

    private var homeHeaderActions: some View {
        HStack(spacing: 4) {
            if selecting {
                selectionControls()
            } else {
                typeFilter
                customizeHomeButton
                if !session.library.notebooks.isEmpty {
                    selectToolButton()
                }
                if !compact { NewButton(press: pressNew).accessibilityIdentifier("homeNewButton").padding(.leading, 4) }
            }
        }
        .accessibilityHidden(headerPinned)
    }

    /// B4b order: with the default layout, Recent (the document list) comes first, as in the frame; only the folders are
    /// above it, because the list is every document and would push them out of reach (THE-153). Once the person has
    /// arranged Home in Customize Home, their order wins; only Recent changes form (the B4b list).
    private var accessibleSections: [HomeSection] {
        let shown = homeLayout.shown
        guard homeSections == HomeLayout.defaultValue, shown.contains(.recent) else { return shown }
        return [.folders, .recent] + shown.filter { $0 != .folders && $0 != .recent }
    }

    /// B4/B4b. Keep the primary list first. The actions keep buttons of their own: in the type filter's menu nobody found them.
    private var accessibleHomePage: some View {
        let docs = homeNotebooks.filter(filteredByKind)
        let largest = typeMetrics.category >= .accessibility4
        return VStack(alignment: .leading, spacing: 16) {
            // Beside the sidebar an upright iPad has no room for the title and every control in one row.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    accessibleHomeTitle(largest: largest)
                    Spacer(minLength: 0)
                    accessibleHomeFilter
                    if !selecting { accessibleHomeActions; accessibleHomeNew }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        accessibleHomeTitle(largest: largest)
                        Spacer(minLength: 0)
                        if !selecting { accessibleHomeNew }
                    }
                    HStack(spacing: 8) {
                        accessibleHomeFilter
                        Spacer(minLength: 0)
                        if !selecting { accessibleHomeActions }
                    }
                }
            }
            .frame(minHeight: largest ? 71 : 61)
            if selecting { selectionControls() }
            if showsGettingStarted { gettingStarted }
            ForEach(accessibleSections) { section in
                if section == .recent {
                    Text("Recent")
                        .font(.custom(MTextStyle.family, fixedSize: largest ? 48 : 36).weight(.semibold))
                        .foregroundStyle(DS.token.textPrimary).accessibilityAddTraits(.isHeader)
                    if docs.isEmpty {
                        WSEmpty(symbol: "line.3.horizontal.decrease", title: "No matching documents",
                                message: "Choose All types to see everything.")
                    } else {
                        accessibleHomeDocuments(docs)
                    }
                } else {
                    homeSection(section, fills: homeLayout.shown.count == 1)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { homeWidth = $0 }
    }

    private func accessibleHomeTitle(largest: Bool) -> some View {
        Text("Home")
            .font(.custom(MTextStyle.family, fixedSize: largest ? 60 : 52).bold())
            .tracking(-0.5).foregroundStyle(DS.token.textPrimary)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("homeTitle")
    }

    private var accessibleHomeFilter: some View {
        MPopUpButton(title: filter == "all" ? "All" : MTypeFilterPopUp.title(for: filter), isFiltered: filter != "all") {
            MTypeFilterPopUp.choices($filter)
        }
        .accessibilityLabel("Type filter").accessibilityValue(MTypeFilterPopUp.title(for: filter))
        .accessibilityIdentifier("libraryFilterButton")
    }

    /// Select, Sort and Customize. Like a bar's buttons they keep their size; a long press shows each with its name large.
    @ViewBuilder private var accessibleHomeActions: some View {
        if !session.library.notebooks.isEmpty { selectToolButton() }
        MMenu {
            librarySortMenuItems(sort: $sort, newestFirst: $newestFirst)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
        }
        .buttonStyle(MToolButtonStyle())
        .accessibilityShowsLargeContentViewer { Label("Sort", systemImage: "arrow.up.arrow.down") }
        .accessibilityLabel("Sort").accessibilityIdentifier("sortButton")
        MToolButton(symbol: "slider.horizontal.3", label: "Customize Home") { customizingHome = true }
            .accessibilityIdentifier("customizeHomeButton")
            .popover(isPresented: $customizingHome, arrowEdge: .top) { customizeHome }
    }

    @ViewBuilder private var accessibleHomeNew: some View {
        if !compact { NewButton(iconOnly: true, filled: true, press: pressNew).accessibilityIdentifier("homeNewButton") }
    }

    private func accessibleHomeDocuments(_ docs: [NotebookSummary]) -> some View {
        let largest = typeMetrics.category >= .accessibility4
        return LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(docs) { notebook in
                let due = session.shared.dueCounts[notebook.id] ?? 0
                let subtitle = "\(notebook.kindName) · \(notebook.pagesText) · \(RecencyLabel.timeOrDay(notebook.modifiedAt))"
                    + (due > 0 ? " · \(MDocCard.dueText(due))" : "")
                documentItem(notebook) {
                    HStack(spacing: 18) {
                        if selecting { MSelectBadge(selected: selectedDocs.contains(notebook.id)) }
                        if !compact {
                            MPageThumbnail(summary: notebook, session: session, paperInset: 5)
                                .frame(width: 110, height: 84)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 12) {
                                MDocIcon(pdf: notebook.hasPDF, size: largest ? 30 : 26)
                                Text(notebook.title)
                                    .font(.custom(MTextStyle.family, fixedSize: largest ? 44 : 33).weight(.medium))
                                    .lineLimit(2)
                            }
                            .foregroundStyle(DS.token.textPrimary)
                            Text(subtitle)
                                .font(.custom(MTextStyle.family, fixedSize: largest ? 36 : 27))
                                .foregroundStyle(DS.token.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 10)
                    .frame(minHeight: largest ? 119 : 105)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) { DS.token.borderSeparator.frame(height: 1) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(notebook.title), \(subtitle)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("homeDocumentList")
    }

    /// Figma V3.5/PopUpButton: filters every section of the page. Notes and Boards join when those types exist.
    var typeFilter: some View { MTypeFilterPopUp(filter: $filter) }

    private var customizeHome: some View {
        ToggleListPopover(title: "Customize Home", message: "Show, hide and reorder sections. If only one section is shown, it fills the screen.",
                          order: homeLayout.order, enabled: homeLayout.enabled, name: \.title,
                          note: { $0 == .favorites || $0 == .openTabs ? "Hidden while empty" : nil },
                          identifier: "customizeHomePopover", itemIdentifier: "homeSection",
                          reset: homeSections == HomeLayout.defaultValue ? nil : { homeSections = HomeLayout.defaultValue }) { homeSections = ToggleList.encode($0, enabled: $1) }
    }

    @ViewBuilder private func homeSection(_ section: HomeSection, fills: Bool) -> some View {
        let all = homeNotebooks.filter(filteredByKind)
        switch section {
        case .favorites:
            let favorites = all.filter(\.isFavorite)
            if !favorites.isEmpty {
                if fills || usesAccessibleHome {
                    homeCards("Favorites", favorites, fills: fills, seeAll: favorites.count > homeColumns ? { select(.favorites) } : nil)
                } else {
                    favoritesShelf(favorites)
                }
            }
        case .recent:
            // The last section is every document (in the sort order, as grid or list), so nothing is out of reach;
            // above other sections it is one row with "See all".
            let last = homeLayout.shown.last == .recent
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    homeSectionHeader("Recent", count: last ? all.count : nil, seeAll: !last && all.count > homeColumns ? { select(.recents) } : nil)
                    if last { viewOptions }
                }
                if last, let sections = dateSections(all) {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 10) {
                                MSectionTitle(title: section.group.title, style: .headlineSmall)
                                    .accessibilityIdentifier("dateGroup_\(section.group.rawValue)")
                                if showsList { documentList(section.items) } else { documentGrid(section.items, columns: homeColumns) }
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("homeRecentGrid")
                } else if last && showsList {
                    documentList(all)
                } else {
                    documentGrid(last ? all : Array(all.prefix(homeColumns)), columns: homeColumns)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("homeRecentGrid")
                }
                if all.isEmpty && filter != "all" {
                    WSEmpty(symbol: "line.3.horizontal.decrease", title: filter == "pdf" ? "No PDFs yet" : "No notebooks yet", message: "Choose All types to see everything.")
                }
            }
        case .openTabs:
            let open = session.openTabs.compactMap { id in all.first { $0.id == id } }
            if !open.isEmpty { homeCards("Open Tabs", open, fills: fills, seeAll: nil) }
        case .folders:
            let folders = session.library.childFoldersByName(of: nil)
            if !folders.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    homeSectionHeader(section.title, seeAll: nil)
                    folderCards(folders)
                }
            }
        }
    }

    /// Sorted by a date, the documents come in groups: today, yesterday, …
    private func dateSections(_ docs: [NotebookSummary]) -> [DateSection<NotebookSummary>]? {
        switch LibrarySort(stored: sort) {
        case .modified: DateGroup.sections(docs, date: \.modifiedAt)
        case .created: DateGroup.sections(docs, date: \.createdAt)
        default: nil
        }
    }

    /// Favorites in one low row, so a single star doesn't push the folders half a page down (UX-106).
    private func favoritesShelf(_ docs: [NotebookSummary]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            homeSectionHeader("Favorites", seeAll: docs.count > homeColumns ? { select(.favorites) } : nil)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(docs) { notebook in
                        documentItem(notebook) {
                            HStack(spacing: 12) {
                                if selecting { MSelectBadge(selected: selectedDocs.contains(notebook.id)) }
                                MPageSheet(summary: notebook, session: session).frame(width: 36, height: 48)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(notebook.title).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                                    Text("\(notebook.pagesText) · \(RecencyLabel.timeOrDay(notebook.modifiedAt))")
                                        .mText(.caption).foregroundStyle(DS.token.textSecondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .frame(width: 220).frame(minHeight: 64)
                            .wsCard(fill: DS.token.surfaceRaised)
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(MPressStyle())
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .scrollIndicators(.hidden).scrollClipDisabled()
            .accessibilityElement(children: .contain).accessibilityIdentifier("homeDocumentGrid")
        }
    }

    private func homeSectionHeader(_ title: String, count: Int? = nil, seeAll: (() -> Void)?) -> some View {
        HStack {
            MSectionTitle(title: title)
            if let count, count > 0 {
                Text(Self.countText(folders: 0, documents: count)).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .accessibilityIdentifier("homeDocumentCount")
            }
            Spacer()
            if let seeAll {
                Button("See all", action: seeAll).buttonStyle(MPressStyle())
                    .mText(.calloutMedium).foregroundStyle(DS.token.accentBlue).mHitOutset()
                    .accessibilityLabel("See all \(title)").accessibilityIdentifier("seeAll_\(title)")
            }
        }
    }

    private func homeCards(_ title: String, _ docs: [NotebookSummary], fills: Bool, seeAll: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            homeSectionHeader(title, seeAll: fills ? nil : seeAll)
            let visibleDocs = fills ? docs : Array(docs.prefix(homeColumns))
            if usesAccessibleHome {
                accessibleHomeDocuments(visibleDocs)
            } else {
                documentGrid(visibleDocs, columns: homeColumns)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("homeDocumentGrid")
            }
        }
    }
}

/// Figma N15b "Bring your notes with you" card: `surface/raised`, `border/subtle`, radius 12, padding 16; a 20 pt
/// blue glyph, the title (Callout/Medium) and a short how-to (Caption, `text/secondary`).
struct MImportSourceCard: View {
    let symbol: String
    let title: String
    let message: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(DS.token.accentBlue)
                    .frame(width: 22, height: 22).padding(.bottom, 4)
                Text(title).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary)
                Text(message).mText(.caption).foregroundStyle(DS.token.textSecondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Text("Choose Files…").mText(.calloutMedium).foregroundStyle(DS.token.accentBlue).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .wsCard(fill: DS.token.surfaceRaised)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(MPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(message)")
        .accessibilityHint("Opens the file picker")
    }
}

/// N15b "Start here": a DocCard-style tile for the tour before it exists (its first page, "4 pages · 2 min").
struct MTourCard: View {
    @State private var image: CGImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10).fill(DS.token.surfaceCanvas)
                .overlay {
                    ZStack {
                        DS.token.paperPage
                        if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                    }
                    .frame(width: 99, height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 1))
                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DS.token.borderSubtle))
                .frame(height: 156)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    MDocIcon(pdf: false).foregroundStyle(DS.token.textSecondary)
                    Text(TourNotebook.title).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary).lineLimit(1)
                }
                Text("\(TourNotebook.pages.count) pages · \(TourNotebook.minutes) min").mText(.caption).foregroundStyle(DS.token.textSecondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(TourNotebook.title), \(TourNotebook.pages.count) pages, \(TourNotebook.minutes) minutes")
        .accessibilityHint("Opens a short tour notebook")
        .task {
            let page = PageInfo(size: .a4)
            let drawn = await ThumbnailCache.shared.image(page: page, content: PageContent(pageID: page.id, elements: TourNotebook.elements(onPage: 0)),
                                                          pdfURL: nil, key: "tour").image
            if !Task.isCancelled { image = drawn }
        }
    }
}

/// Figma: DocCard `30:3821` (Corner=Tags), changed by the owner (THE-151): the first page is the card, without the well
/// around it. The tags are in its top-trailing corner; the title (Callout/Medium), then the type icon and
/// "3 pages · 14:02" (Caption) are centered below. The room for the page is A4 upright; a shorter page (a slide) stands at the bottom of
/// it, so the titles of a row line up.
struct MDocCard: View {
    let summary: NotebookSummary
    let session: AppSession
    /// The folder's name, where the page shows documents of every folder.
    var folder: String? = nil
    /// T3a: nil outside selection mode; otherwise whether this card is picked (check badge and an `accent/blue` ring).
    var selected: Bool? = nil
    @State private var hovered = false
    private var due: Int { session.shared.dueCounts[summary.id] ?? 0 }

    var body: some View {
        let tags = session.library.tags.filter { summary.tagIDs.contains($0.id) }
        VStack(spacing: 10) {
            Color.clear
                .aspectRatio(PageSize.a4.width / PageSize.a4.height, contentMode: .fit)
                .overlay(alignment: .bottom) { page(tags: tags) }
                .frame(maxWidth: 220)   // the page's `pixels` are sharp up to here at 2x (iPad, Mac)
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // Always two lines high, so the dates of a row line up (UX-100).
                    Text(summary.title).mText(.calloutMedium).foregroundStyle(DS.token.textPrimary).lineLimit(2, reservesSpace: true)
                    if summary.isFavorite { MFavoriteStar() }
                }
                HStack(spacing: 6) {
                    MDocIcon(pdf: summary.hasPDF, size: 14)
                    Text("\(summary.pagesText) · \(RecencyLabel.timeOrDay(summary.modifiedAt))").lineLimit(2)
                    DocumentBadges(summary: summary, session: session)
                }
                .mText(.caption).foregroundStyle(DS.token.textSecondary)
                if let folder { MFolderName(name: folder) }
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(tags: tags))
    }

    private func page(tags: [Tag]) -> some View {
        let edge = RoundedRectangle(cornerRadius: DS.radius.row)
        return MPageSheet(summary: summary, session: session, pixels: 640, cornerRadius: DS.radius.row)
            .overlay(alignment: .topTrailing) {
                // Names, not initials: two tags often start with the same letter (UX-100).
                ViewThatFits(in: .horizontal) {
                    MTagPills(tags: tags, limit: 2)
                    MTagPills(tags: tags, limit: 1)
                }
                .padding(8).accessibilityHidden(true)
            }
            .overlay {
                if selected == true { edge.strokeBorder(DS.token.accentBlue, lineWidth: 2) }
                else if hovered { edge.strokeBorder(DS.token.accentBlue.opacity(0.35)) }
                else { edge.strokeBorder(DS.token.borderSubtle) }   // the edge of dark paper in dark mode
            }
            .overlay(alignment: .topLeading) {
                if let selected { MSelectBadge(selected: selected).padding(10) }
            }
    }

    static func dueText(_ due: Int) -> String { due == 1 ? "1 card due" : "\(due) cards due" }

    /// Figma: "<title>, <type>, <pages>, edited <time>, tags <names>", and the cards to review today.
    private func accessibilityText(tags: [Tag]) -> String {
        var parts = [summary.title, summary.hasPDF ? "PDF" : "notebook", summary.pagesText, "edited \(RecencyLabel.timeOrDay(summary.modifiedAt))"]
        if let folder { parts.append("in \(folder)") }
        if !tags.isEmpty { parts.append("tags \(tags.map(\.name).joined(separator: ", "))") }
        if due > 0 { parts.append(Self.dueText(due)) }
        return parts.joined(separator: ", ")
    }
}

/// The first page on a `surface/canvas` well, for rows; a card shows the page alone.
struct MPageThumbnail: View {
    let summary: NotebookSummary
    let session: AppSession
    var paperInset: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: 10).fill(DS.token.surfaceCanvas)
            .overlay {
                MPageSheet(summary: summary, session: session)
                    .padding(.vertical, paperInset).padding(.horizontal, paperInset == 8 ? 12 : paperInset)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DS.token.borderSubtle))
    }
}

/// The first page as a sheet with its own proportions, as large as fits, with a light shadow.
struct MPageSheet: View {
    let summary: NotebookSummary
    let session: AppSession
    /// The longer side of the picture: twice the sheet's longer side in points, or more.
    var pixels = ThumbnailCache.smallPixels
    var cornerRadius: CGFloat = 1
    @State private var image: CGImage?
    @State private var aspect: CGFloat = 0.707   // A4, the usual paper

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.white
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            }   // blank paper until then: drawn lines would be seen going away
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color.black.opacity(0.1), lineWidth: 0.25))
        .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
        .accessibilityHidden(true)
        .task(id: summary.modifiedAt) {
            if let value = try? await ThumbnailCache.shared.image(rootURL: session.library.rootURL, notebook: summary, pixels: pixels), !Task.isCancelled {
                image = value.image
                if let image { aspect = CGFloat(image.width) / CGFloat(max(1, image.height)) }
            }
        }
        // A grid can keep the state of cards that scrolled away, and a card's picture takes 1 MB. The task runs again
        // when the card comes back.
        .onDisappear { image = nil }
    }
}
