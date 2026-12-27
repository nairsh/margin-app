import Foundation
import Testing
@testable import MarginCore

/// Which state lets Delete reach the ink (THE-64).
struct EditorKeysTests {
    @Test func deleteReachesTheSelectionOnlyWithNoFieldAndNoSheet() {
        for hasSelection in [true, false] {
            for isTyping in [true, false] {
                for sheetIsOpen in [true, false] {
                    let keys = EditorKeys(hasSelection: hasSelection, isTyping: isTyping, sheetIsOpen: sheetIsOpen)
                    #expect(keys.reachSelection == (hasSelection && !isTyping && !sheetIsOpen))
                }
            }
        }
    }

    @Test func pasteNeedsNoSelection() {
        #expect(EditorKeys(hasSelection: false, isTyping: false, sheetIsOpen: false).reachPage)
        #expect(!EditorKeys(hasSelection: true, isTyping: true, sheetIsOpen: false).reachPage)
        #expect(!EditorKeys(hasSelection: true, isTyping: false, sheetIsOpen: true).reachPage)
    }
}
