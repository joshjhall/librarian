"""Split a Bash command line into the simple commands it runs.

Used by token_attribute_engine.classify_bash, which needs each command's words
and whether it redirects output into a file (#1576).

Why not a regex: of 6,409 real commands containing a `>`, 2,529 had one inside
quotes (`grep '>' f`, `awk '$1 > 3'`), where it is not a redirect. Why not
shlex: in POSIX mode it drops the quotes, so `'>'` and `>` become the same token,
and in non-POSIX mode it does not recognize quotes that start mid-word.

This is a scanner, not a Bash parser. Keywords (`do`, `then`) come back as
ordinary words, and malformed input yields a best guess rather than an error.
"""

from __future__ import annotations

from typing import NamedTuple

BLANKS = " \t\r"
WORD_BREAKS = BLANKS + "\n;|&()<>"

# Redirect targets that are not files. `/dev/fd/N` is matched by prefix.
NOT_FILES = frozenset("/dev/null /dev/stdout /dev/stderr /dev/tty".split())

# Words that can come before a `[[` or `case` that is still a keyword.
BEFORE_KEYWORD = frozenset(
    "if elif while until then else do ! { function time -p coproc".split()
)

# Substitutions nested deeper than this are not read: the scanner recurses, and a
# RecursionError on one odd command would abort a whole report.
MAX_DEPTH = 50

# After this many `<<` with no closing line, the rest are taken for shifts. Each
# search reads to the end of the text, so without a limit the time is quadratic.
MAX_UNCLOSED = 20


class Segment(NamedTuple):
    """One simple command: its unquoted words, and where its output goes.

    `writes_file` is about any output, so `2>err.txt` sets it. `hides_stdout` is
    about standard output alone, and `>/dev/null` sets that one.
    """

    words: list[str]
    writes_file: bool
    hides_stdout: bool = False


def split_commands(command: str) -> list[Segment]:
    """The simple commands of `command`, including those in substitutions.

    Comments and heredoc bodies are skipped, the bodies whole: Bash does run a
    `$(...)` in an unquoted one, but it is not listed (#1576 asks for this).
    A command inside `$(...)`, backticks or a subshell is listed before the
    command that contains it.
    """
    scanner = _Scanner(command)
    scanner.commands()
    return scanner.segments


class _Scanner:
    def __init__(self, text: str) -> None:
        self.text = text
        self.pos = 0
        self.depth = 0
        self.closer = ""  # `)` inside a `$(...)` or subshell
        self.segments: list[Segment] = []
        self.not_arithmetic: set[int] = set()  # where a `((` is two subshells
        self.heredocs: list[tuple[str, bool]] = []  # (delimiter, strip tabs)
        self.unclosed = 0  # heredocs whose closing line was not found

    def at(self, prefix: str) -> bool:
        return self.text.startswith(prefix, self.pos)

    def commands(self) -> None:
        """Read commands up to the current closer, or the end of the text."""
        words: list[str] = []
        writes = hides = False
        descriptor = ""  # the digits touching the next redirect: `2>f`
        in_test = False  # inside `[[ ... ]]`, where operators are words
        keyword_next = True  # a `[[` or `case` here would be a keyword
        open_cases = 0  # `case` without its `esac`: a `)` may end a pattern

        def flush() -> None:
            nonlocal words, writes, hides, keyword_next
            if words or writes:
                self.segments.append(Segment(words, writes, hides))
            words, writes, hides, keyword_next = [], False, False, True

        while self.pos < len(self.text):
            char = self.text[self.pos]
            if char == self.closer and not (char == ")" and (open_cases or in_test)):
                self.pos += 1
                break
            if char in BLANKS or self.at("\\\n"):
                self.skip_blanks()
            elif char == "\n":
                if not in_test:
                    flush()
                self.newline()
            elif char == "#":
                self.skip_comment()
            elif char in "<>()|&" and in_test:
                words.append(char)
                self.pos += 1
            elif char in "<>" or self.at("&>"):
                wrote, hid = self.redirect(descriptor)
                writes, hides, descriptor = writes or wrote, hides or hid, ""
            elif self.at("((") and self.skip_arithmetic():
                pass
            elif char == "(":
                flush()
                self.nested()
            elif open_cases and (self.at(";;") or self.at(";&")):
                flush()
                self.pos += 3 if self.at(";;&") else 2
                self.skip_case_pattern()
            elif char in ";|&)":
                flush()
                self.pos += 1
            else:
                start = self.pos
                word = self.word()
                raw = self.text[start : self.pos]
                if raw in ("[[", "case") and keyword_next:
                    in_test = in_test or raw == "[["
                    open_cases += raw == "case"
                elif raw == "]]":
                    in_test = False
                elif raw == "esac" and not words and open_cases:
                    open_cases -= 1
                # Digits touching a redirect are its file descriptor: `2>f`.
                if raw.isdigit() and self.text[self.pos : self.pos + 1] in ("<", ">"):
                    descriptor = raw
                else:
                    if word not in BEFORE_KEYWORD and words[-1:] != ["function"]:
                        keyword_next = False
                    words.append(word)
                if raw == "in" and words[-3:-2] == ["case"] and open_cases:
                    flush()
                    self.skip_case_pattern()
                elif raw.endswith("=") and self.at("("):
                    self.skip_array()
        flush()

    def nested(self) -> None:
        """Read the commands of a substitution whose opener ends at `pos`."""
        if self.depth >= MAX_DEPTH:
            self.pos = len(self.text)
            return
        outer, self.closer = self.closer, ")"
        self.depth += 1
        self.pos += 1
        self.commands()
        self.depth -= 1
        self.closer = outer

    def word(self) -> str:
        """Read one word, removing its quotes. Empty at a word break."""
        out: list[str] = []
        while self.pos < len(self.text):
            char = self.text[self.pos]
            if char in WORD_BREAKS or char == self.closer:
                break
            self.part(out)
        return "".join(out)

    def part(self, out: list[str], in_string: bool = False) -> None:
        """Read one quoted string, `${...}`, substitution or character.

        `in_string` is for a `${...}` inside double quotes, where an apostrophe
        is literal but a double quote still opens a nested string.
        """
        if in_string and (self.at("'") or self.at("$'")):
            self.expand(out)
        elif self.at("'"):
            end = self.find_or_end("'", self.pos + 1)
            out.append(self.text[self.pos + 1 : end])
            self.pos = end + 1
        elif self.at("$'"):
            self.pos += 2
            self.quoted("'", out)
        elif self.at('"') or self.at('$"'):
            self.pos += 1 + self.at("$")
            self.quoted('"', out)
        elif self.at("${"):
            self.parameter(out, in_string)
        else:
            self.expand(out, in_string)

    def parameter(self, out: list[str], in_string: bool) -> None:
        """Read a `${...}`, where blanks, `#` and `>` are literal."""
        if self.depth >= MAX_DEPTH:
            self.pos = len(self.text)
            return
        self.depth += 1
        self.pos += 2
        out.append("${")
        while self.pos < len(self.text) and not self.at("}"):
            self.part(out, in_string)
        self.depth -= 1
        self.pos += 1
        out.append("}")

    def quoted(self, quote: str, out: list[str]) -> None:
        """Read up to `quote`. Only double quotes expand substitutions."""
        while self.pos < len(self.text) and not self.at(quote):
            if quote == '"' and self.at("${"):
                self.parameter(out, in_string=True)
            elif quote == '"' or self.at("\\"):
                self.expand(out, in_string=True)
            else:
                out.append(self.text[self.pos])
                self.pos += 1
        self.pos += 1

    def backticks(self, in_string: bool) -> None:
        """Read a backtick substitution.

        Bash takes the text up to the next backtick with no backslash, whatever
        its quotes, removes one level of backslashes, and then parses it.
        """
        self.pos += 1
        escapes = "`$\\" + ('"' if in_string else "")
        body: list[str] = []
        while self.pos < len(self.text) and not self.at("`"):
            if self.at("\\"):
                self.pos += 1
                if self.text[self.pos : self.pos + 1] not in tuple(escapes):
                    body.append("\\")
            body.append(self.text[self.pos : self.pos + 1])
            self.pos += 1
        self.pos += 1
        if self.depth < MAX_DEPTH:
            inner = _Scanner("".join(body))
            inner.depth = self.depth + 1
            inner.commands()
            self.segments += inner.segments

    def expand(self, out: list[str], in_string: bool = False) -> None:
        """Read one character, escape or substitution into `out`."""
        if self.at("\\"):
            escaped = self.text[self.pos + 1 : self.pos + 2]
            out.append("" if escaped == "\n" else escaped)
            self.pos += 2
        elif self.at("$(("):
            self.pos += 1
            if self.skip_arithmetic():
                out.append("$(())")
            else:
                self.nested()
                out.append("$()")
        elif self.at("$("):
            self.pos += 1
            self.nested()
            out.append("$()")
        elif self.at("`"):
            self.backticks(in_string)
            out.append("$()")
        else:
            out.append(self.text[self.pos])
            self.pos += 1

    def redirect(self, descriptor: str = "") -> tuple[bool, bool]:
        """Read one redirect: whether it writes a file, and hides stdout."""
        if self.at("<(") or self.at(">("):
            self.pos += 1
            self.nested()
            return False, False
        if self.at("<<") and not self.at("<<<"):
            self.pos += 2
            strip_tabs = self.at("-")
            self.pos += strip_tabs
            self.skip_blanks()
            self.heredocs.append((self.word(), strip_tabs))
            return False, False

        operators = ("&>>", "&>", ">>", ">|", ">&", ">", "<<<", "<>", "<&", "<")
        operator = next(op for op in operators if self.at(op))
        self.pos += len(operator)
        self.skip_blanks()
        target = self.word()
        if operator.startswith("<") or not target:
            return False, False
        if operator == ">&" and (target == "-" or target.rstrip("-").isdigit()):
            return False, False  # duplicates or closes a descriptor
        writes = target not in NOT_FILES and not target.startswith("/dev/fd/")
        return writes, descriptor in ("", "1") and (writes or target == "/dev/null")

    def skip_blanks(self) -> None:
        while self.pos < len(self.text):
            if self.at("\\\n"):
                self.pos += 2
            elif self.text[self.pos] in BLANKS:
                self.pos += 1
            else:
                break

    def skip_comment(self) -> None:
        self.pos = self.find_or_end("\n")

    def skip_array(self) -> None:
        """Skip the elements of `name=(...)`, reading their substitutions."""
        self.pos += 1
        while self.pos < len(self.text) and not self.at(")"):
            if self.at("#"):
                self.skip_comment()
            elif self.at("<(") or self.at(">("):
                self.redirect()
            elif self.at("\n"):
                self.newline()
            elif self.text[self.pos] in WORD_BREAKS:
                self.pos += 1
            else:
                self.part([])
                self.word()
        self.pos += 1

    def skip_case_pattern(self) -> None:
        """Skip a `case` pattern and its `)`, or nothing at `esac`.

        With no `)` this reads to the end, never back: a rescan would double the
        work at each nested `case`, and Bash rejects such a command anyway.
        """
        while self.pos < len(self.text):
            if self.at("#"):
                self.skip_comment()
            elif self.at("\n"):
                self.newline()
            elif self.text[self.pos] in BLANKS or self.at("\\\n"):
                self.skip_blanks()
            else:
                break
        after = self.text[self.pos + 4 : self.pos + 5]
        if self.at("esac") and (after in WORD_BREAKS or after == self.closer):
            return
        if self.at("("):
            self.pos += 1
        while self.pos < len(self.text) and not self.at(")"):
            self.part([])
        self.pos += 1

    def skip_arithmetic(self) -> bool:
        """Skip a `((...))`, where `>` compares and `<<` shifts.

        Substitutions inside it are still read. False, without moving, when the
        opening pair is not closed by an adjacent `))`: Bash reads `((a) | b)` as
        a subshell inside another.
        """
        start, listed = self.pos, len(self.segments)
        heredocs = self.heredocs.copy()
        if start in self.not_arithmetic or self.depth >= MAX_DEPTH:
            return False
        self.depth += 1
        level = 0
        inner_end = None  # where the second `(` was closed
        while self.pos < len(self.text):
            if self.at("("):
                level += 1
                self.pos += 1
            elif self.at(")"):
                level -= 1
                self.pos += 1
                if level == 1 and inner_end is None:
                    inner_end = self.pos
                if level == 0:
                    break
            else:
                self.part([])
        self.depth -= 1
        if level == 0 and inner_end == self.pos - 1:
            return True
        # Remembered, or nested failures would each be read twice per level.
        self.not_arithmetic.add(start)
        self.pos = start
        del self.segments[listed:]
        self.heredocs = heredocs
        return False

    def newline(self) -> None:
        """Pass a newline and the bodies of the heredocs opened before it.

        A body whose delimiter never comes is read as commands. Its `<<` was
        probably a shift (`let x<<=1`), and skipping would hide all that follows.
        """
        self.pos += 1
        for delimiter, strip_tabs in self.heredocs:
            if self.unclosed >= MAX_UNCLOSED:
                break
            pos = self.pos
            while pos < len(self.text):
                end = self.find_or_end("\n", pos)
                line = self.text[pos:end]
                body = line.lstrip("\t") if strip_tabs else line
                if body == delimiter:
                    self.pos = end + 1
                    break
                # Bash also accepts `$(cat <<E ... E)`.
                if self.closer and body.startswith(delimiter + self.closer):
                    self.pos = end - len(body) + len(delimiter)
                    break
                pos = end + 1
            else:
                self.unclosed += 1
        self.heredocs.clear()

    def find_or_end(self, needle: str, start: int | None = None) -> int:
        found = self.text.find(needle, self.pos if start is None else start)
        return len(self.text) if found < 0 else found
