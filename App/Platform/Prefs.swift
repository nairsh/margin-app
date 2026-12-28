import MarginCore
import SwiftUI

/// One setting kept on this device: its key and what it is until the user changes it.
struct Pref<Value: Sendable>: Sendable {
    let key: String
    let fallback: Value
    init(_ key: String, _ fallback: Value) { self.key = key; self.fallback = fallback }
}

/// Every setting the app keeps on this device (never synced). A new one is one line here plus its UI: read and write it
/// with `value`, or in a view with `@AppStorage(Prefs.theme) private var theme`.
/// The keys are on people's devices: renaming one resets that setting.
enum Prefs {
    // Settings
    static let theme = Pref("MarginTheme", AppTheme.system)
    /// Unset = by device (`EditorState.storedDrawWithFinger`).
    static let drawWithFinger = Pref("MarginDrawWithFinger", false)
    #if os(iOS)
    static let startScreen = Pref("MarginStartScreen", StartScreen.home)
    static let sidebarItemCounts = Pref("MarginShowSidebarItemCounts", true)
    static let opensInNewTab = Pref("MarginOpenDocumentsInNewTab", false)
    #endif

    // Library
    static let homeSections = Pref("MarginHomeSections", HomeLayout.defaultValue)
    static let sidebarLayout = Pref("MarginSidebarLayout", SidebarLayout.defaultValue)
    /// The sidebar rows shown open: "recents", "favorites", "more".
    static let sidebarOpen = Pref("MarginSidebarOpen", "")
    static let recentSearches = Pref("MarginRecentSearches", Data())
    /// Home's "Get started" row was closed.
    static let gettingStartedClosed = Pref("MarginGettingStartedClosed", false)
    static let newestFirst = Pref("MarginLibraryNewestFirst", true)
    static let listMode = Pref("MarginLibraryListMode", false)
    static let librarySort = Pref("MarginLibrarySort", "modified")
    /// Written by `NewDocumentMemory`.
    static let newDocumentOptions = Pref(NewDocumentMemory.defaultKey, Data())

    // Editor
    /// Top to bottom or left to right, in every document (THE-134).
    static let pageDirection = Pref("MarginPageDirection", PageDirection.vertical)
    static let openTabs = Pref("MarginOpenTabs", [String]())
    static let activeTab = Pref("MarginActiveTab", "")
    static let showPages = Pref("MarginShowPages", false)
    static let toolbarLayout = Pref(ToolbarLayout.storageKey, ToolbarLayout.defaultValue)
    static let toolOptions = Pref("MarginToolOptions", Data())
    static let focusDock = Pref("MarginFocusDock", "")
    static let focusExpandedDock = Pref("MarginFocusExpandedDock", "")
    /// Leftover recordings the user already knows about.
    static let toldRecordings = Pref("MarginToldRecordings", [String]())

    /// Where they are kept. UI tests and screenshot runs have their own, so they never touch real settings.
    static var store: UserDefaults { TestHooks.current.reset ? UserDefaults(suiteName: testDomain)! : .standard }
    static var testDomain: String {
        TestHooks.current.screenshotState == nil ? "com.nairsh.margin.uitest-settings" : "com.nairsh.margin.screenshot-settings"
    }
}

extension Pref {
    /// What is saved; nil when nothing is.
    var stored: Value? {
        guard let object = Prefs.store.object(forKey: key) else { return nil }
        // A launch argument (`-MarginShowPages NO`) arrives as text; `bool(forKey:)` reads both.
        return Value.self == Bool.self ? Prefs.store.bool(forKey: key) as? Value : object as? Value
    }
    var value: Value { stored ?? fallback }
    /// nil forgets the setting.
    func save(_ value: Value?) {
        if let value { Prefs.store.set(value, forKey: key) } else { Prefs.store.removeObject(forKey: key) }
    }
}

extension Pref where Value: RawRepresentable, Value.RawValue == String {
    var stored: Value? { Prefs.store.string(forKey: key).flatMap(Value.init) }
    var value: Value { stored ?? fallback }
    func save(_ value: Value?) { Pref<String>(key, "").save(value?.rawValue) }
}

extension AppStorage {
    init(_ pref: Pref<Value>) where Value == Bool { self.init(wrappedValue: pref.fallback, pref.key, store: Prefs.store) }
    init(_ pref: Pref<Value>) where Value == String { self.init(wrappedValue: pref.fallback, pref.key, store: Prefs.store) }
    init(_ pref: Pref<Value>) where Value == Data { self.init(wrappedValue: pref.fallback, pref.key, store: Prefs.store) }
    init(_ pref: Pref<Value>) where Value: RawRepresentable, Value.RawValue == String {
        self.init(wrappedValue: pref.fallback, pref.key, store: Prefs.store)
    }
}
