"""Just enough Swift lexing to tell code, comments and strings apart."""
import bisect, functools, re


class Literal:
    """A string literal. `parts` are the fixed pieces around interpolations: "tool\\(x)_a" -> ["tool", "_a"]."""
    __slots__ = ("start", "end", "line", "parts")

    def __init__(self, start, end, line, parts):
        self.start, self.end, self.line, self.parts = start, end, line, parts

    @property
    def text(self):
        return self.parts[0] if len(self.parts) == 1 else None


@functools.lru_cache(maxsize=None)
def scan(source):
    """Returns (code, literals): the source with comments and string contents blanked (same offsets), and every literal,
    including those inside interpolations."""
    code, literals, n = list(source), [], len(source)
    newlines = [i for i, c in enumerate(source) if c == "\n"]

    def blank(a, b):
        for i in range(a, min(b, n)):
            if code[i] != "\n":
                code[i] = " "

    def string(i):
        start = i
        hashes = 0
        while source[i] == "#":
            hashes += 1
            i += 1
        quote = '"""' if source.startswith('"""', i) else '"'
        i += len(quote)
        close, escape = quote + "#" * hashes, "\\" + "#" * hashes
        parts, piece, mark = [], [], i
        while i < n:
            if source.startswith(close, i):
                blank(mark, i)
                i += len(close)
                break
            if source.startswith(escape, i):
                i += len(escape)
                if i < n and source[i] == "(":
                    blank(mark, i)
                    parts.append("".join(piece))
                    piece = []
                    i = mark = body(i + 1, ")")
                else:
                    piece.append({"n": "\n", "t": "\t"}.get(source[i:i + 1], source[i:i + 1]))
                    i += 1
            elif quote == '"' and source[i] == "\n":
                blank(mark, i)   # unterminated: the parse check reports it
                break
            else:
                piece.append(source[i])
                i += 1
        parts.append("".join(piece))
        literals.append(Literal(start, i, bisect.bisect_left(newlines, start) + 1, parts))
        return i

    def body(i, until=None):
        depth = 0
        while i < n:
            c = source[i]
            if source.startswith("//", i):
                j = source.find("\n", i)
                j = n if j < 0 else j
                blank(i, j)
                i = j
            elif source.startswith("/*", i):
                level, j = 1, i + 2
                while j < n and level:
                    if source.startswith("/*", j):
                        level, j = level + 1, j + 2
                    elif source.startswith("*/", j):
                        level, j = level - 1, j + 2
                    else:
                        j += 1
                blank(i, j)
                i = j
            elif c == '"' or (c == "#" and re.match(r"#+\"", source[i:i + 8])):
                i = string(i)
            elif until and c == "(":
                depth, i = depth + 1, i + 1
            elif until and c == ")":
                i += 1
                if depth == 0:
                    return i
                depth -= 1
            else:
                i += 1
        return i

    body(0)
    literals.sort(key=lambda l: l.start)
    return "".join(code), literals


def line_of(source, offset):
    return source.count("\n", 0, offset) + 1
