import Foundation

/// The pages of Settings (Figma R5 `136:30032`), in sidebar order. The iPad sheet lists them on the left; the
/// Mac Settings window stacks them. `ai` is not in the frame: AI has a switch that turns every AI feature on or
/// off, and it needs a home (see docs/UI/implementation-plan.md, 4d).
public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general, writing, appearance, sync, ai, about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: "General"
        case .writing: "Writing & Pencil"
        case .appearance: "Appearance"
        case .sync: "Sync & backup"
        case .ai: "AI"
        case .about: "About"
        }
    }

    /// SF Symbol name of the sidebar icon.
    public var symbol: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .writing: "pencil"
        case .appearance: "circle.lefthalf.filled"
        case .sync: "icloud"
        case .ai: "sparkles"
        case .about: "info.circle"
        }
    }

    /// The page to show when Settings opens: the one last shown, or General.
    public static func restored(_ stored: String?) -> SettingsSection {
        stored.flatMap(SettingsSection.init(rawValue:)) ?? .general
    }
}

/// First launch (Figma N15b `136:44826`): Home welcomes the reader while the library holds nothing at all.
public enum FirstLaunch {
    /// True while there are no documents and no folders. Recently deleted documents count as nothing. `damaged`: there
    /// was something, but it can't be read; "Welcome" would look as if everything were gone.
    public static func showsWelcome(documentCount: Int, folderCount: Int, damaged: Bool = false) -> Bool {
        documentCount == 0 && folderCount == 0 && !damaged
    }

    /// The tour and the import stay in reach on Home after the first document, until the person closes the row or has
    /// clearly settled in (UX-025).
    public static func showsGettingStarted(documentCount: Int, closed: Bool) -> Bool { !closed && (1...5).contains(documentCount) }
}
