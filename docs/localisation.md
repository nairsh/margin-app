# English first; translation is a later pass of its own

**Status:** accepted (owner, 23 Dec 2026; THE-61).

**Today.** All text is written in the code, in English. There is no string catalog, component titles are plain `String`s, about 400 labels are typed in place, and about 50 places choose between one and many by hand (`count == 1 ? …`).

**Decision.** No translation work now, and no preparation in feature branches. New screens keep writing plain English, with the one/many choice made wherever a count is shown.

**Recommendation for the later pass,** in this order:
1. Component titles (`M*`) take `LocalizedStringResource`. Xcode can then collect the texts by itself.
2. Add `Localizable.xcstrings`, and replace the hand-written one/many choices with its plural rules.
3. Texts made in `MarginCore` (errors, notices, sync messages) need their own catalog in the package.
4. Translate one language completely and check it with large text, before adding more.

**What waiting costs.** Mostly routine edits: more call sites to go through later. It changes no file format and no saved data.
