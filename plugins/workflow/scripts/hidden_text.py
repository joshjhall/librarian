"""hidden_text: replace unprintable characters and hidden variation selectors (#1836).

github-runs.py, lane_env.py and librarian-config.py quote text that someone else
wrote. Each shows a hidden character in its own way, by one shared rule. The
`printable` function of librarian-config.sh is the bash twin.
"""

from __future__ import annotations

import re
from collections.abc import Callable

# isprintable() accepts the variation selectors (category Mn), but they are
# invisible. U+E0100-E01EF are hidden, and so is any run of two or more of either
# range, which can encode bytes the reader never sees. One U+FE00-FE0F directly
# after a visible character stays: it can change how an emoji or CJK character is
# drawn. A space is not visible, nor is a replaced character (NUL here), nor one
# that prints but draws nothing (U+034F, the Hangul and Khitan fillers,
# U+17B4-17B5, the Mongolian selectors, U+2800, U+1D159). Those last ones stay in the
# text themselves (#1837). Same rule as _HIDDEN_SELECTORS in ship-issue/sizing.py
# (#1828).
_SELECTORS = re.compile(
    r"[\uFE00-\uFE0F\U000E0100-\U000E01EF]{2,}"
    r"|[\U000E0100-\U000E01EF]"
    r"|(?<![^\s\x00\u034F\u115F\u1160\u17B4\u17B5\u180B-\u180D\u180F\u2800\u3164\uFFA0"
    r"\U00016FE4\U0001D159])[\uFE00-\uFE0F]"
)


def _unprintable(char: str) -> bool:
    return not char.isprintable()


def replace_hidden(
    text: str,
    show: Callable[[str], str],
    hidden: Callable[[str], bool] = _unprintable,
) -> str:
    """TEXT with ``show(c)`` for each ``hidden`` character and hidden selector."""
    # One mark per character, so the marks and TEXT stay aligned.
    marks = "".join("\x00" if hidden(c) else c for c in text)
    marks = _SELECTORS.sub(lambda m: "\x00" * len(m[0]), marks)
    return "".join(
        show(c) if mark == "\x00" else c for c, mark in zip(text, marks, strict=True)
    )
