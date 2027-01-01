"""setup_redact: hide the secret part of a URL in text that setup prints (#1385).

A webhook's URL often holds its token, so only the scheme and the host are shown.
"""

from __future__ import annotations

import re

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
_CONTINUED = re.compile(r"\\[ \t]*\r?\n\s*")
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


def url(value: str) -> str:
    """One event sink. A value that is no URL is hidden whole."""
    if _URL.search(_decoded(value)) is None:
        return HIDDEN
    hidden = _hide(value)
    return value if hidden is None else hidden


def toml(text: str) -> str:
    """TOML text with its URLs hidden. It keeps the number of lines."""

    def token(match: re.Match[str]) -> str:
        raw = match[0]
        hidden = _hide(raw)
        if hidden is None:
            return raw
        end = ""
        if raw[0] != "#":
            end = raw[:3] if raw[:3] in ('"""', "'''") else raw[0]
        more = f"\n{HIDDEN}" * raw.count("\n")
        return hidden.replace("\n", " ") + more + end

    return _TOKEN.sub(token, text)
