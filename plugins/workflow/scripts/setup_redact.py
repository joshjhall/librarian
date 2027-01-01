"""setup_redact: hide the secret part of a URL in text that setup prints (#1385).

A webhook's URL often holds its token, so only the scheme and the host are shown. An
event sink can also be written without a scheme, so its strings are found by key too,
and a comment is cut at the first word that could be one.
"""

from __future__ import annotations

import re

import setup_toml

HIDDEN = "(hidden)"

# The parts of valid TOML that can hold a URL: strings and comments. A comment whose
# line ends in a backslash takes the next comment line with it, because that may be a
# commented-out string that continues there.
_TOKEN = re.compile(
    r'"""(?:\\.|[^\\])*?"{3,5}'
    r"|'''.*?'{3,5}"
    r'|"(?:\\.|[^"\\\n])*"'
    r"|'[^'\n]*'"
    r"|#[^\n]*(?:(?:(?<=\\)|(?<=\\\r))\n[ \t]*#[^\n]*)*",
    re.DOTALL,
)
_URL = re.compile(
    r"(?P<scheme>https?(?=:/)|[a-z][a-z0-9+.-]*(?=://)):/+(?P<host>[^/?#\s\"'\\,]*)",
    re.IGNORECASE,
)
_HOST = re.compile(r"(?:[\w.-]+|\[[0-9a-f:.]+\])(?::\d+)?", re.IGNORECASE)
# A word in a comment that could be an event sink without its scheme. A file name can
# look the same, and is hidden too: telling the two apart would miss some hosts.
_WORD = re.compile(r"(?<!\S)[\"'(\[]*+(?P<word>(?:\S*[/?@:]|\S+#)(?=\S))")
_CONTINUED = re.compile(r"\\[ \t]*\r?\n\s*")
_KEY_END = re.compile(r"[ \t]*[=.]")
_ESCAPE = re.compile(r"\\(?:u([0-9a-fA-F]{4})|U([0-9a-fA-F]{8})|x([0-9a-fA-F]{2}))")


def _decoded(text: str) -> str:
    """The text with TOML's numeric escapes and line continuations resolved."""

    def char(match: re.Match[str]) -> str:
        code = int(match[1] or match[2] or match[3], 16)
        usable = code <= 0x10FFFF and not 0xD800 <= code <= 0xDFFF
        return chr(code) if usable else match[0]

    return _ESCAPE.sub(char, _CONTINUED.sub("", text))


def _hide(text: str) -> str | None:
    """The text up to its first URL's host, or None if there is nothing to hide.

    Everything after that host goes, not only the URL: where a URL ends in a comment
    or a malformed string is a guess.
    """
    plain = _decoded(text)
    url = _URL.search(plain)
    if url is None:
        return None
    rest = plain[url.end() :]
    if _HOST.fullmatch(url["host"]) and not rest.strip("/\"')],. \t\r\n"):
        return None
    host = url["host"].rpartition("@")[2]
    # With an @ further on, this may be a user name and the start of a password.
    if not _HOST.fullmatch(host) or (":" in host and "@" in rest):
        return f"{plain[: url.start()]}{url['scheme']}://{HIDDEN}"
    return f"{plain[: url.start()]}{url['scheme']}://{host}/{HIDDEN}"


def _hide_comment(text: str) -> str | None:
    """As _hide(), and it also hides from the first word that could be a sink."""
    plain = _decoded(text)
    text_at = len(plain) - len(plain.lstrip("#"))
    marks, plain = plain[:text_at], plain[text_at:]
    url, word = _URL.search(plain), _WORD.search(plain)
    if word is None or (url is not None and url.start() <= word.start("word")):
        return _hide(text)
    return f"{marks}{plain[: word.start('word')]}{HIDDEN}"


def _sinks(text: str) -> list[tuple[int, int]]:
    """Where the statements that set events.sinks are, as offsets in TEXT.

    Text that cannot be read as statements counts as one, so that nothing is missed.
    """
    try:
        found = setup_toml.statements(text.replace("\r\n", "\n").split("\n"))
    except setup_toml.CannotEdit:
        return [(0, len(text))]
    starts = [0]
    for line in text.split("\n"):
        starts.append(starts[-1] + len(line) + 1)
    spans = []
    for item in found:
        body = item.data if item.table == "events" else item.data.get("events")
        if not item.header and isinstance(body, dict) and "sinks" in body:
            spans.append((starts[item.start], starts[item.end]))
    return spans


def url(value: str) -> str:
    """One event sink. A value that does not start as a URL is hidden whole."""
    if _URL.match(_decoded(value)) is None:
        return HIDDEN
    hidden = _hide(value)
    return value if hidden is None else hidden


def toml(text: str) -> str:
    """TOML text with its URLs and event sinks hidden. It keeps the number of lines."""
    sinks = _sinks(text)

    def token(match: re.Match[str]) -> str:
        raw = match[0]
        end = ""
        if raw[0] == "#":
            hidden = _hide_comment(raw)
        else:
            end = raw[:3] if raw[:3] in ('"""', "'''") else raw[0]
            hidden = _hide(raw)
            # A quoted key is a string too, and is no secret.
            is_key = _KEY_END.match(text, match.end()) is not None
            inside = any(start <= match.start() < stop for start, stop in sinks)
            if inside and not is_key:
                value = raw[len(end) : -len(end)]
                if url(value) == HIDDEN:
                    hidden = end + HIDDEN
        if hidden is None:
            return raw
        more = f"\n{HIDDEN}" * raw.count("\n")
        return hidden.replace("\n", " ") + more + end

    return _TOKEN.sub(token, text)
