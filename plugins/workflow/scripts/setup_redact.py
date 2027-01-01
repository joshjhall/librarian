"""setup_redact: hide the secret part of a URL in text that setup prints (#1385).

A webhook's URL often holds its token, so only the scheme and the host are shown. An
event sink can also be written without a scheme, so its strings are found by key too.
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
# A host and the start of its path or query, with no scheme, as in a commented-out sink.
_BARE = re.compile(
    r"(?<![^\s\"'(\[,=#])(?P<before>[^\s\"']*?[@:<])?"
    r"(?P<host>(?:(?:[\w-]+\.)+[a-z]{2,}|\d{1,3}(?:\.\d{1,3}){3}|localhost"
    r"|\[[0-9a-f:.]+\])(?::\d+)?|[\w-]+:\d+)[/?#](?=\S)",
    re.IGNORECASE,
)
# Any word with a path or query. Too wide for most comments, which may name a file.
_PATH = re.compile(r"[^\s\"']*[/?](?=\S)")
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


def _hide_comment(text: str, near_sinks: bool) -> str | None:
    """As _hide(), and it also finds a host with a path but no scheme.

    Near the sinks, or if the comment names them, any word with a path is hidden.
    """
    plain = _decoded(text)
    full, bare = _URL.search(plain), _BARE.search(plain)
    path = _PATH.search(plain) if near_sinks or "sinks" in plain else None
    # The earliest one decides. On a tie, the one that can still show the host.
    found = [match for match in (full, bare, path) if match is not None]
    first = min(found, key=lambda match: match.start(), default=None)
    if first is None or first is full:
        return _hide(text)
    shown = HIDDEN
    if first is bare:
        # As in _hide(), a user name and the start of a password can look like a host.
        odd = ":" in bare["host"] and "@" in plain[bare.end() :]
        if not odd and (bare["before"] or "@").endswith("@"):
            shown = f"{bare['host']}/{HIDDEN}"
    return plain[: first.start()] + shown


Span = tuple[int, int]


def _sinks(text: str) -> tuple[list[Span], list[Span]]:
    """Offsets of the statements that set events.sinks, and of the [events] tables.

    Text that cannot be read as statements counts as both, so that nothing is missed.
    """
    try:
        found = setup_toml.statements(text.replace("\r\n", "\n").split("\n"))
    except setup_toml.CannotEdit:
        return [(0, len(text))], [(0, len(text))]
    starts = [0]
    for line in text.split("\n"):
        starts.append(starts[-1] + len(line) + 1)
    sinks = []
    for item in found:
        body = item.data if item.table == "events" else item.data.get("events")
        if not item.header and isinstance(body, dict) and "sinks" in body:
            sinks.append((starts[item.start], starts[item.end]))
    headers = [item for item in found if item.header]
    ends = [starts[item.start] for item in headers[1:]] + [len(text)]
    tables = [
        (starts[item.start], end)
        for item, end in zip(headers, ends, strict=False)
        if item.table == "events"
    ]
    return sinks, [*sinks, *tables]


def _within(at: int, spans: list[Span]) -> bool:
    return any(start <= at < end for start, end in spans)


def url(value: str) -> str:
    """One event sink. A value that does not start as a URL is hidden whole."""
    if _URL.match(_decoded(value)) is None:
        return HIDDEN
    hidden = _hide(value)
    return value if hidden is None else hidden


def toml(text: str) -> str:
    """TOML text with its URLs and event sinks hidden. It keeps the number of lines."""
    sinks, near = _sinks(text)

    def token(match: re.Match[str]) -> str:
        raw = match[0]
        end = ""
        if raw[0] == "#":
            hidden = _hide_comment(raw, _within(match.start(), near))
        else:
            end = raw[:3] if raw[:3] in ('"""', "'''") else raw[0]
            hidden = _hide(raw)
            # A quoted key is a string too, and is no secret.
            is_key = _KEY_END.match(text, match.end()) is not None
            if _within(match.start(), sinks) and not is_key:
                value = raw[len(end) : -len(end)]
                if url(value) == HIDDEN:
                    hidden = end + HIDDEN
        if hidden is None:
            return raw
        more = f"\n{HIDDEN}" * raw.count("\n")
        return hidden.replace("\n", " ") + more + end

    return _TOKEN.sub(token, text)
