# scripts/check.sh

Fast checks before a commit. They need no build: about 2 seconds, plus MarginCore's tests on Linux when docker is there.

| Check | Fails when | What to do |
|---|---|---|
| Swift syntax | a Swift file doesn't parse (types and names are not checked) | fix it; a build is still needed |
| No UI imports in MarginCore | `MarginCore` imports SwiftUI, UIKit or AppKit | move that code to `App/` |
| UI-test identifiers | a UI test names an id that isn't in `App/` or the command catalog | rename it in the test, or list it in `ui-ids-allowed.txt` with the reason |
| Design tokens | a file has more bypasses than `token-baseline.tsv` allows | use `DS.token`, `.mText`, `M*` components, `DS.motion` |
| Xcode project | a Swift file is missing from the generated project (Mac only) | `xcodegen generate` |
| MarginCore tests on Linux | see `scripts/linux-core/README.md` | fix it |

- **The ratchet:** counts may only go down. After removing bypasses run `scripts/check.sh --update-baseline`. Code moved to a new file is fine as long as the app's total doesn't grow. For code moved into an existing file, add `--allow-increase` and say why in the commit. It counts raw fonts and colours, the old `DS.surface/text/type/accent/line`, `horizontalSizeClass`, `WS*`/`DS*` types, animations without Reduce Motion, and launch-flag reads outside `TestHooks.swift`. `App/Debug/` and the generated tokens don't count.
- **Labels aren't checked:** a UI test that finds a control by its English label can still go stale.
- **On a Mac** the parser is `xcrun swiftc`, and the core tests are left to `swift test`.
- `scripts/check.sh --self-test` breaks a copy of the code in 14 ways and checks that the right check notices each one.
