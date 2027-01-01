"""Unit tests for plugins/workflow/scripts/setup_redact.py (#1385)."""

from __future__ import annotations

import pytest
from conftest import load_tool

sr = load_tool("plugins/workflow/scripts/setup_redact.py")


@pytest.mark.parametrize(
    ("value", "shown"),
    [
        ("https://h.example", "https://h.example"),
        ("https://h.example:8443/", "https://h.example:8443/"),
        ("http://[::1]:80", "http://[::1]:80"),
        ("https://h.example/s3cret", "https://h.example/(hidden)"),
        ("https://h.example?k=s3cret", "https://h.example/(hidden)"),
        ("https://h.example#s3cret", "https://h.example/(hidden)"),
        ("HTTPS://h.example/s3cret", "HTTPS://h.example/(hidden)"),
        ("https:/h.example/s3cret", "https://h.example/(hidden)"),
        ("https://me:s3cret@h.example", "https://h.example/(hidden)"),
        ("https://u:s3cret@h.example:8/", "https://h.example:8/(hidden)"),
        ("http://[s3cret", "http://(hidden)"),
        ("https://me:12/s3cret@h.example", "https://(hidden)"),
        ("https://s3cret:x/y", "https://(hidden)"),
        ("h.example/s3cret", "(hidden)"),
        ("h.example/s3cret?u=https://h.example", "(hidden)"),
        ("", "(hidden)"),
    ],
)
def test_url_shows_only_the_scheme_and_host(value, shown):
    assert sr.url(value) == shown


@pytest.mark.parametrize(
    ("text", "shown"),
    [
        (
            'a = ["https://h/x", "https://i/y"]',
            'a = ["https://h/(hidden)", "https://i/(hidden)"]',
        ),
        ("a = 'https://h/x'", "a = 'https://h/(hidden)'"),
        ('a = "https://h/x y"', 'a = "https://h/(hidden)"'),
        (r'a = "https://h/x\"y"', 'a = "https://h/(hidden)"'),
        (r'a = "\u0068ttps://h/x"', 'a = "https://h/(hidden)"'),
        (r'a = "https:\U0000002F/h\u002Fx"', 'a = "https://h/(hidden)"'),
        (r'a = "https\x3a//h/x"', 'a = "https://h/(hidden)"'),
        (r'a = "https://h\u0022/x"', 'a = "https://h/(hidden)"'),
        (r'a = "https://h/\uD800x"', 'a = "https://h/(hidden)"'),
        ("# https://h/x and https://i/y", "# https://h/(hidden)"),
        (r"# \u0068ttps://h/x", "# https://h/(hidden)"),
        ("# don't: 'https://h/a'b'", "# don't: 'https://h/(hidden)"),
        ('b = "a#b" # https://h/x', 'b = "a#b" # https://h/(hidden)'),
        ('a = """https://h/\\\n  x"""', 'a = """https://h/(hidden)\n(hidden)"""'),
        (
            "a = '''\nhttps://h/x\n'''",
            "a = ''' https://h/(hidden)\n(hidden)\n(hidden)'''",
        ),
        (
            '# """https://h/\\\n#  x"""\nb = 1',
            '# """https://h/(hidden)\n(hidden)\nb = 1',
        ),
    ],
)
def test_toml_hides_every_url_and_keeps_the_line_count(text, shown):
    assert sr.toml(text) == shown
    assert shown.count("\n") == text.count("\n")


@pytest.mark.parametrize("end", ["\n", "\r\n"])
@pytest.mark.parametrize(
    ("text", "shown"),
    [
        (
            '[events]\nsinks = ["h.example/s3cret", "https://h.example"]\n',
            '[events]\nsinks = ["(hidden)", "https://h.example"]\n',
        ),
        (
            "[events]\n\"sinks\" = [\n  'h/s3cret',\n]\n[a]\nb = 'h/x'\n",
            "[events]\n\"sinks\" = [\n  '(hidden)',\n]\n[a]\nb = 'h/x'\n",
        ),
        ('events.sinks = ["h/s3cret"]\n', 'events.sinks = ["(hidden)"]\n'),
        ('"events".sinks = ["h/s3cret"]\n', '"events".sinks = ["(hidden)"]\n'),
        (
            'events = { "sinks" = ["h/s3cret?u=https://i"] }\n',
            'events = { "sinks" = ["(hidden)"] }\n',
        ),
        (
            '[events]\nsinks = ["""h/\\\n  s3cret"""]\n',
            '[events]\nsinks = ["""(hidden)\n(hidden)"""]\n',
        ),
        # Not TOML, so the sinks cannot be told from the rest.
        ('sinks = ["h/s3cret"\n', 'sinks = ["(hidden)"\n'),
    ],
)
def test_toml_hides_a_sink_that_has_no_scheme(text, shown, end):
    given = text.replace("\n", end)
    assert sr.toml(given).replace("\r", "") == shown


@pytest.mark.parametrize(
    ("text", "shown"),
    [
        ('# sinks = ["h.example/s3cret"]', '# sinks = ["(hidden)'),
        (
            "[a]\n# sinks = [\n#  'h/s3cret',\n# ]",
            "[a]\n# sinks = [\n#  '(hidden)\n# ]",
        ),
        ("#h.example:80/s3cret", "#(hidden)"),
        ("#https://h.example/s3cret", "#https://h.example/(hidden)"),
        ("## [::1]:80/s3cret", "## [(hidden)"),
        ("# 10.1.2.3/s3cret", "# (hidden)"),
        ("# h.example?k=s3cret", "# (hidden)"),
        ("# h.example#s3cret", "# (hidden)"),
        ("# h.example./s3cret", "# (hidden)"),
        ("# s3cret@h.example", "# (hidden)"),
        ("# h.example/'s3cret", "# (hidden)"),
        ("# s3cret'@h.example", "# (hidden)"),
        ('# sinks = ["h.example/\'s3cret"]', '# sinks = ["(hidden)'),
        ('# sinks=["h/s3cret"]', "# (hidden)"),
        ("# me:s3cret@h.example", "# (hidden)"),
        ("# url:https://h.example/s3cret", "# (hidden)"),
        (r"# h.example\u002fs3cret", "# (hidden)"),
        ("# h.example/s3cret https://i/x", "# (hidden)"),
        ("# https://i/x h.example/s3cret", "# https://i/(hidden)"),
        ("# the sink: h/s3cret  # old", "# the sink: (hidden)"),
        # A file name cannot be told from a host.
        ("# see docs/a.md", "# see (hidden)"),
    ],
)
def test_toml_cuts_a_comment_at_a_word_that_could_be_a_sink(text, shown):
    assert sr.toml(text) == shown


@pytest.mark.parametrize(
    "text",
    [
        "# why: #1385? it isn't 'on' / off & so on.\n",
        "# See https://h.example.\n",
        'a = "https://h.example/"\n',
        'a = ""\nb = """"""\nc = "x\\u0041"  # note: a / b\n',
        "level = 3\n",
    ],
)
def test_toml_leaves_text_with_nothing_to_hide_as_it_is(text):
    assert sr.toml(text) == text
