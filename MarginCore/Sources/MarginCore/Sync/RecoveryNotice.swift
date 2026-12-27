import Foundation

/// A notebook another device deleted for good while this device held work it never saw: sync kept that work in a
/// copy under a new id (ADR-015, docs/sync.md "Recovered copies").
public struct RecoveryNotice: Identifiable, Equatable, Sendable {
    static let titleSuffix = " (Recovered)"
    /// The purged notebook.
    public let id: UUID
    public let copyID: UUID
    public var copyTitle: String
    /// The purged notebook's title. It is gone from the library by now, but sync names the copy "<title> (Recovered)".
    public let originalTitle: String?

    public init(id: UUID, copyID: UUID, copyTitle: String) {
        self.id = id
        self.copyID = copyID
        self.copyTitle = copyTitle
        let suffix = Self.titleSuffix
        if copyTitle.hasSuffix(suffix) && copyTitle.count > suffix.count {
            originalTitle = String(copyTitle.dropLast(suffix.count))
        } else {
            originalTitle = nil
        }
    }

    /// One sentence for the banner and VoiceOver.
    public static func message(_ notices: [RecoveryNotice]) -> String {
        guard notices.count == 1, let notice = notices.first else {
            return "Your changes to \(notices.count) notebooks deleted on other devices were kept in copies."
        }
        let kept: String = "Your changes were kept in “\(notice.copyTitle)”."
        guard let original = notice.originalTitle else { return "A notebook was deleted on another device. " + kept }
        return "“\(original)” was deleted on another device. " + kept
    }
}
