# Single-stroke letter shapes for the handwriting recall test

`futural`, `rowmans` (print styles) and `scripts`, `cursive` (joined styles) are Hershey fonts: vector letters
digitised by Dr. A. V. Hershey at the U.S. National Bureau of Standards. The data is in the public domain. These
copies come from the MIT-licensed `Hershey-Fonts` 2.1.0 package on PyPI, which adds the first line (cap, base and
bottom lines).

Format (one glyph per line after the header, ASCII 32 upwards): 5 characters of glyph number, 3 of vertex-pair
count, then pairs of characters, each a coordinate as its distance from `R`. The first pair is the glyph's left and
right edge; ` R` lifts the pen. y grows downwards.

`HandwritingRecallTests` turns them into pen strokes with per-writer slant, size, spacing, baseline drift and
wobble. That is a stand-in for real handwriting, not a replacement: see docs/search.md.
