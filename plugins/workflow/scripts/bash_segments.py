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


class Segment(NamedTuple):
    """One simple command: its unquoted words, and whether it writes a file."""

    words: list[str]
    writes_file: bool


def split_commands(command: str) -> list[Segment]:
    """The simple commands of `command`, including those in substitutions.

    Heredoc bodies and comments are skipped. A command inside `$(...)`, backticks
    or a subshell is listed before the command that contains it.
    """
    scanner = _Scanner(command)
    scanner.commands()
    return scanner.segments


class _Scanner:
    def __init__(self, text: str) -> None:
        self.text = text
        self.pos = 0
        self.closer = ""  # what ends the substitution being read, if any
        self.segments: list[Segment] = []
        self.heredocs: list[tuple[str, bool]] = []  # (delimiter, strip tabs)

    def at(self, prefix: str) -> bool:
        return self.text.startswith(prefix, self.pos)

    def commands(self) -> None:
        """Read commands up to the current closer, or the end of the text."""
        words: list[str] = []
        writes = False

        def flush() -> None:
            nonlocal words, writes
            if words or writes:
                self.segments.append(Segment(words, writes))
            words, writes = [], False

        while self.pos < len(self.text):
            char = self.text[self.pos]
            if char == self.closer:
                self.pos += 1
                break
            if char in BLANKS or self.at("\\\n"):
                self.skip_blanks()
            elif char == "\n":
                flush()
                self.pos += 1
                self.skip_heredoc_bodies()
            elif char == "#":
                self.pos = self.find_or_end("\n")
            elif char in "<>" and "[[" in words and "]]" not in words:
                words.append(char)  # a string comparison
                self.pos += 1
            elif char in "<>" or self.at("&>"):
                writes = self.redirect() or writes
            elif self.at("(("):
                self.skip_arithmetic()
            elif char == "(":
                flush()
                self.nested(")")
            elif char in ";|&)":
                flush()
                self.pos += 1
            else:
                start = self.pos
                word = self.word()
                # Digits touching a redirect are its file descriptor: `2>f`.
                is_fd = self.text[start : self.pos].isdigit()
                if not (is_fd and self.text[self.pos : self.pos + 1] in ("<", ">")):
                    words.append(word)
        flush()

    def nested(self, closer: str) -> None:
        """Read the commands of a substitution whose opener ends at `pos`."""
        outer, self.closer = self.closer, closer
        self.pos += 1
        self.commands()
        self.closer = outer

    def word(self) -> str:
        """Read one word, removing its quotes. Empty at a word break."""
        out: list[str] = []
        while self.pos < len(self.text):
            char = self.text[self.pos]
            if char in WORD_BREAKS or char == self.closer:
                break
            if char == "'":
                end = self.find_or_end("'", self.pos + 1)
                out.append(self.text[self.pos + 1 : end])
                self.pos = end + 1
            elif self.at("$'"):
                self.pos += 2
                self.quoted("'", out)
            elif char == '"':
                self.pos += 1
                self.quoted('"', out)
            elif self.at("${"):
                end = self.find_or_end("}")
                out.append(self.text[self.pos : end + 1])
                self.pos = end + 1
            else:
                self.expand(out)
        return "".join(out)

    def quoted(self, quote: str, out: list[str]) -> None:
        """Read up to `quote`. Only double quotes expand substitutions."""
        while self.pos < len(self.text) and not self.at(quote):
            if quote == '"' or self.at("\\"):
                self.expand(out)
            else:
                out.append(self.text[self.pos])
                self.pos += 1
        self.pos += 1

    def expand(self, out: list[str]) -> None:
        """Read one character, escape or substitution into `out`."""
        if self.at("\\"):
            escaped = self.text[self.pos + 1 : self.pos + 2]
            out.append("" if escaped == "\n" else escaped)
            self.pos += 2
        elif self.at("$(("):
            self.pos += 1
            self.skip_arithmetic()
            out.append("$(())")
        elif self.at("$("):
            self.pos += 1
            self.nested(")")
            out.append("$()")
        elif self.at("`"):
            self.nested("`")
            out.append("$()")
        else:
            out.append(self.text[self.pos])
            self.pos += 1

    def redirect(self) -> bool:
        """Read one redirect. True when it writes to a file."""
        if self.at("<(") or self.at(">("):
            self.pos += 1
            self.nested(")")
            return False
        if self.at("<<") and not self.at("<<<"):
            self.pos += 2
            strip_tabs = self.at("-")
            self.pos += strip_tabs
            self.skip_blanks()
            self.heredocs.append((self.word(), strip_tabs))
            return False

        operators = ("&>>", "&>", ">>", ">|", ">&", ">", "<<<", "<>", "<&", "<")
        operator = next(op for op in operators if self.at(op))
        self.pos += len(operator)
        self.skip_blanks()
        target = self.word()
        if operator.startswith("<") or not target:
            return False
        if operator == ">&" and (target == "-" or target.rstrip("-").isdigit()):
            return False  # duplicates or closes a descriptor
        return target not in NOT_FILES and not target.startswith("/dev/fd/")

    def skip_blanks(self) -> None:
        while self.pos < len(self.text):
            if self.at("\\\n"):
                self.pos += 2
            elif self.text[self.pos] in BLANKS:
                self.pos += 1
            else:
                break

    def skip_arithmetic(self) -> None:
        """Skip a balanced `((...))`, where `>` compares and `<<` shifts."""
        depth = 0
        while self.pos < len(self.text):
            depth += {"(": 1, ")": -1}.get(self.text[self.pos], 0)
            self.pos += 1
            if depth == 0:
                break

    def skip_heredoc_bodies(self) -> None:
        for delimiter, strip_tabs in self.heredocs:
            while self.pos < len(self.text):
                end = self.find_or_end("\n")
                line = self.text[self.pos : end]
                self.pos = end + 1
                if (line.lstrip("\t") if strip_tabs else line) == delimiter:
                    break
        self.heredocs.clear()

    def find_or_end(self, needle: str, start: int | None = None) -> int:
        found = self.text.find(needle, self.pos if start is None else start)
        return len(self.text) if found < 0 else found
