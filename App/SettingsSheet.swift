import MarginCore
import SwiftUI

/// How the app looks: follow the system, or always light or dark.
enum AppTheme: String, CaseIterable {
    case system, light, dark
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

/// Figma R5 `136:30032` (with S1 `137:44376` and S4a `137:60253`): Settings as a sheet on iPad in regular width.
/// The sections on the left (on `surface/sidebar`), the chosen page on the right with its title and Done.
/// iPhone, narrow windows and the Mac Settings window stack the same pages (`SettingsStack`).
struct SettingsSheet: View {
    let shared: SharedLibrary
    let openTour: () -> Void
    let done: () -> Void
    @State private var section: SettingsSection = .general
    @Environment(\.dynamicTypeSize) private var typeSize
    /// B4: at the accessibility text sizes the sheet takes the height there is and the section names have room.
    private var large: Bool { typeSize.isAccessibilitySize }
    /// The column of section names, and the sidebar colour drawn behind it.
    private var columnWidth: CGFloat { large ? 360 : 230 }
    @Environment(\.mTypeMetrics) private var typeMetrics

    var body: some View {
        HStack(spacing: 0) {
            // Scrolls once the rows outgrow the sheet (they grow with Dynamic Type; at AX5 eight rows need ~576 pt).
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings").mText(.titleMedium).foregroundStyle(DS.token.textPrimary)
                        .accessibilityAddTraits(.isHeader).padding(.horizontal, 8).padding(.top, 22).padding(.bottom, 14)
                    ForEach(SettingsSection.shown) { item in
                        MSidebarRow(title: item.title(shared), selected: item == section, action: { section = item }) {
                            Image(systemName: item.symbol(shared)).font(.system(size: large ? CGFloat(typeMetrics.sidebarIconSize) - 4 : 15)).foregroundStyle(DS.token.textPrimary)
                        }
                        .accessibilityIdentifier("settingsSection_\(item.rawValue)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: columnWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            // VoiceOver reads the section list as one group ("Settings, Sections"), then the page.
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings sections")

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(section.title(shared)).mText(.titleMedium).foregroundStyle(DS.token.textPrimary)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("settingsPageTitle")
                    Spacer()
                    Button("Done", action: done).buttonStyle(.mPlain).keyboardShortcut(.defaultAction)
                        .accessibilityLabel("Done, close settings")
                        .accessibilityIdentifier("settingsDone")
                }
                .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 8)
                ScrollView {
                    SettingsPage(shared: shared, section: section, openTour: openTour)
                        .padding(.horizontal, 28).padding(.bottom, 28)
                }
                .id(section)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settingsSheet")
        .frame(minWidth: 600, idealWidth: large ? 980 : 820, maxWidth: large ? 980 : 820,
               minHeight: 480, idealHeight: large ? 1200 : 560, maxHeight: large ? .infinity : 560)
        .presentationSizing(.fitted)
        // Behind the whole sheet, which iPadOS makes a little taller than its content: the sidebar reaches both edges.
        .presentationBackground {
            HStack(spacing: 0) {
                DS.token.surfaceSidebar.frame(width: columnWidth - 1)
                DS.token.borderSeparator.frame(width: 1)
                DS.token.surfaceWindow
            }
        }
        .tint(DS.token.accentBlue)
    }
}

extension SettingsSection {
    /// The iPhone's library and editor have no sidebar, tabs, start screen or quick creation: General would be empty.
    @MainActor static var shown: [SettingsSection] {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone { return allCases.filter { $0 != .general } }
        #endif
        return allCases
    }
    /// "Sync & backup" is only about backups while sync isn't available.
    @MainActor func title(_ shared: SharedLibrary) -> String { self == .sync && shared.syncStatus() == .off ? "Backup" : title }
    @MainActor func symbol(_ shared: SharedLibrary) -> String { self == .sync && shared.syncStatus() == .off ? "archivebox" : symbol }
}

/// Every page stacked, with the same rows as the iPad sheet: the Mac Settings window (⌘,), iPhone and narrow windows.
struct SettingsStack: View {
    let shared: SharedLibrary
    let openTour: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            ForEach(SettingsSection.shown) { section in
                VStack(alignment: .leading, spacing: 12) {
                    Text(section.title(shared)).mText(.headline).foregroundStyle(DS.token.textPrimary).accessibilityAddTraits(.isHeader)
                    SettingsPage(shared: shared, section: section, openTour: openTour)
                }
            }
        }
    }
}

/// One page of Settings. Only settings that exist are shown; rows from the frames without a feature yet are left out
/// (listed in docs/UI/implementation-plan.md, 4d). Stored keys are the old ones.
struct SettingsPage: View {
    let shared: SharedLibrary
    let section: SettingsSection
    let openTour: () -> Void
    @State private var error: String?
    @State private var storageUsed: String?
    @AppStorage(Prefs.theme) private var theme
    @AppStorage(Prefs.pageDirection) private var pageDirection
    #if os(iOS)
    @State private var drawWithFinger = EditorState.storedDrawWithFinger
    @AppStorage(Prefs.startScreen) private var startScreen
    @AppStorage(Prefs.sidebarItemCounts) private var showItemCounts
    @AppStorage(Prefs.opensInNewTab) private var opensInNewTab
    #endif
    @AppStorage(Prefs.newDocumentOptions) private var paperOptionsData
    private var library: LibraryStore { shared.library }
    private var settings: LibrarySettings { library.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: section == .sync ? 16 : 20) { page }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The Mac's Settings window can open before a library window has read settings.json; never write over it.
            .disabled(!shared.isLoaded)
            .task {
                if !shared.isLoaded {
                    do { try shared.load() } catch { self.error = "Couldn't read your settings: \(error.localizedDescription)" }
                }
                if section == .about { storageUsed = await library.storageUsed() }
            }
            .messageAlert("Settings problem", message: $error)
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .general: general
        case .writing: writing
        case .appearance: appearance
        case .sync: sync
        case .ai: ai
        case .about: about
        }
    }

    // MARK: General (R5)

    @ViewBuilder private var general: some View {
        MSettingsGroup(title: "New notebooks", footer: "New Notebook opens a page straight away on this paper. New Notebook with Options… asks first.") {
            defaultPaper
        }
        #if os(iOS)
        MSettingsGroup(title: "Library") {
            MMenu {
                ForEach(StartScreen.allCases) { screen in
                    MMenuChoice(title: screen.title, chosen: screen == startScreen) { startScreen = screen }
                }
            } label: {
                MSettingsRow(title: "Start screen", value: startScreen.title, chevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settingsStartScreen")
            switchRow("Show item counts in sidebar", "settingsItemCounts", $showItemCounts)
            switchRow("Open documents in a new tab", "settingsNewTab", $opensInNewTab)
        }
        #endif
    }

    private var defaultPaper: some View {
        let memory = NewDocumentMemory(defaults: Prefs.store)
        let options = NewDocumentMemory.decode(paperOptionsData)
        return MMenu {
            MSubmenu("Template") {
                ForEach(NewDocumentOptions.templatePatterns, id: \.self) { pattern in
                    MMenuChoice(title: NewDocumentOptions.name(of: pattern), chosen: pattern == options.paper.pattern) {
                        var next = options
                        next.select(pattern)
                        memory.save(next)
                    }
                }
            }
            MSubmenu("Color") {
                ForEach(PaperColour.allCases, id: \.self) { colour in
                    MMenuChoice(title: colour.title, chosen: colour == options.paper.colour) {
                        var next = options
                        next.paper.select(colour)
                        memory.save(next)
                    }
                }
            }
            MSubmenu("Size") {
                ForEach(NewDocumentPaperSize.allCases, id: \.self) { size in
                    MMenuChoice(title: size.title, chosen: size == options.paperSize) {
                        var next = options
                        next.select(size: size)
                        memory.save(next)
                    }
                }
            }
        } label: {
            MSettingsRow(title: "Default paper",
                         value: "\(NewDocumentOptions.name(of: options.paper.pattern)), \(options.paperSize.title)",
                         chevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settingsDefaultPaper")
    }

    // MARK: Writing & Pencil

    @ViewBuilder private var writing: some View {
        #if os(iOS)
        MSettingsGroup(title: "Apple Pencil", footer: "With only the Pencil drawing, your finger scrolls and zooms the page.") {
            switchRow("Only draw with Apple Pencil", "drawWithFingerToggle", Binding(get: { !drawWithFinger }, set: {
                drawWithFinger = !$0
                shared.setDrawWithFinger(drawWithFinger)
            }))
        }
        MSettingsGroup(title: "Erasing", footer: "Scribble quickly over ink with the pen or pencil tool to delete it.") {
            switchRow("Scribble to erase", "scribbleErasesToggle", Binding(get: { shared.toolOptions.options[EditorTool.pen.rawValue]?.scribbleErases ?? false },
                                                                         set: { shared.toolOptions.options[EditorTool.pen.rawValue]?.scribbleErases = $0 }))
        }
        #endif
        MSettingsGroup(title: "Handwriting", footer: "Underlines handwritten words that may be misspelled. Tap one for suggestions.") {
            switchRow("Check handwriting spelling", "spellcheckToggle", binding(\.spellcheck) { $0.spellcheck = $1 })
        }
        MSettingsGroup(title: "Your dictionary") {
            if settings.userDictionary.isEmpty {
                Text("Words you add from a spelling suggestion show up here.").mText(.callout).foregroundStyle(DS.token.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
            }
            ForEach(settings.userDictionary.sorted(), id: \.self) { word in
                // One VoiceOver element: the word, with "Remove word" as its action (the trash button).
                MSettingsRow(title: word) {
                    Button { update { $0.userDictionary.remove(word) } } label: {
                        Image(systemName: "trash").foregroundStyle(DS.token.accentRed).tapTarget()
                    }
                    .buttonStyle(.plain).accessibilityLabel("Remove \(word)").accessibilityIdentifier("removeWord_\(word)")
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    // MARK: Appearance (S4a)

    @ViewBuilder private var appearance: some View {
        MSettingsGroup(title: "App") {
            // Each segment is its own button ("System", "Light", "Dark", with Selected). The row title is hidden from
            // VoiceOver (the segmented control is labelled "App appearance") so the title is not read twice.
            MSettingsRow(title: "App appearance") {
                // Each segment is its own button, labelled by its title and marked Selected (a segmented control
                // that is one element cannot be changed by a double-tap). Identifiers stay `System` / `Light` /
                // `Dark` (MSegmented's default), which UI tests look up.
                MSegmented(items: AppTheme.allCases.map { .init(id: $0, title: $0.title) }, selection: $theme)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("App appearance")
                    .accessibilityValue(theme.title)
                    .accessibilityIdentifier("themePicker")
            }
        }
        MSettingsGroup(title: "Pages", footer: "Scroll down to the next page, or swipe sideways to it. This applies to every document.") {
            MSettingsRow(title: "Page direction") {
                MSegmented(items: PageDirection.allCases.map { .init(id: $0, title: $0.title, identifier: "pageDirection_\($0.rawValue)") }, selection: $pageDirection)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Page direction")
            }
        }
    }

    // MARK: Sync & backup (frame S1)

    @ViewBuilder private var sync: some View {
        let status = shared.syncStatus()
        if status != .off {
            let state = HStack(spacing: 12) {
                Image(systemName: status.footerSymbol).font(.system(size: 20))
                    .foregroundStyle(status.isError ? DS.token.accentRed : (status == .synced ? Color.green : DS.token.textSecondary)).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("iCloud · \(status == .synced ? "Up to date" : status.footerMessage)").mText(.bodyMedium).foregroundStyle(DS.token.textPrimary)
                    Text(syncDetail(status.message, isUpToDate: status == .synced)).mText(.caption).foregroundStyle(DS.token.textSecondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settingsSyncStatus")
                }
            }
            let check = Button("Check for Changes") { Task { await shared.sync?.syncNow() } }.buttonStyle(.mSecondary)
                .disabled(shared.sync == nil).accessibilityIdentifier("settingsSyncNow")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { state; Spacer(minLength: 8); check }
                VStack(alignment: .leading, spacing: 12) { state; check }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .frame(minHeight: 70)
            .background(DS.token.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.token.borderSubtle))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sync status")
            MSettingsGroup(title: "iCloud") {
                valueRow("If a document changed on two devices", "Keep both")
            }
        }
        BackupSettings(shared: shared, backup: shared.backup)
    }

    private func syncDetail(_ message: String, isUpToDate: Bool) -> String {
        guard isUpToDate else { return message }
        let count = library.notebooks.count
        return "\(message) · \(count == 1 ? "1 document" : "\(count) documents")"
    }

    // MARK: AI, About

    @ViewBuilder private var ai: some View {
        MSettingsGroup(title: "On this device", footer: "Ask questions about your notes and get summaries and outlines, with links back to the page. Your notes stay here.") {
            switchRow("Use AI features", "aiToggle", Binding(get: { settings.ai.aiEnabled }, set: { on in
                let saved = update {
                    $0.ai.aiEnabled = on
                    if !on { $0.ai.cloudAllowed = false }   // turning AI off also takes back the cloud opt-in
                }
                if saved, !on { shared.closeAskAI() }
            }))
            // Only when it can't run, with what to do. Read again every few seconds: a download ends while Settings is open.
            if OnDeviceModel.status != .available {
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    MSettingsRow(title: OnDeviceModel.message(OnDeviceModel.status))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("modelStatus")
            }
        }
    }

    @ViewBuilder private var about: some View {
        MSettingsGroup(title: "Margin") {
            valueRow("Version", Self.version)
            storageRow
            Button(action: openTour) { MSettingsRow(title: TourNotebook.title, chevron: true, subtitle: "Four short pages to try things out") }
                .buttonStyle(.plain).accessibilityIdentifier("settingsTour")
        }
    }

    private var storageRow: some View {
        valueRow("Used on this device", storageUsed ?? "Measuring…", spoken: storageUsed ?? "Measuring")
            .accessibilityIdentifier("storageUsed")
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    // MARK: Helpers

    /// A row that only shows something: one VoiceOver element, the title and its value.
    private func valueRow(_ title: String, _ value: String, spoken: String? = nil) -> some View {
        MSettingsRow(title: title, value: value)
            .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityValue(spoken ?? value)
    }

    /// The row draws the title; the switch keeps `title` as its VoiceOver label (labelsHidden only hides the drawn copy).
    private func switchRow(_ title: String, _ id: String, _ isOn: Binding<Bool>) -> some View {
        MSettingsRow(title: title, accessoryReadsTitle: true) {
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.marginSwitch)
                .accessibilityIdentifier(id)
        }
    }

    private func binding(_ key: KeyPath<LibrarySettings, Bool>, set: @escaping (inout LibrarySettings, Bool) -> Void) -> Binding<Bool> {
        Binding(get: { settings[keyPath: key] }, set: { value in update { set(&$0, value) } })
    }

    /// Saves a settings change; on failure shows why and returns false.
    @discardableResult private func update(_ change: (inout LibrarySettings) -> Void) -> Bool {
        do { try library.updateSettings(change); return true } catch {
            self.error = "Couldn't save the setting: \(error.localizedDescription)"
            return false
        }
    }
}

extension LibraryStore {
    /// The library folder's size on disk, measured off the main actor.
    func storageUsed() async -> String {
        let url = rootURL
        return await Task.detached(priority: .utility) { ByteCountFormatter.string(fromByteCount: diskSize(of: url), countStyle: .file) }.value
    }
}

private func diskSize(of url: URL) -> Int64 {
    var total: Int64 = 0
    let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
    guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
    for case let file as URL in files {
        let values = try? file.resourceValues(forKeys: Set(keys))
        if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
    }
    return total
}

#if os(iOS)
/// Settings > where the iPad library opens.
enum StartScreen: String, CaseIterable, Identifiable {
    case home, recents, favorites

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var location: LibraryRoute {
        switch self {
        case .home: .home
        case .recents: .recents
        case .favorites: .favorites
        }
    }
}
#endif
