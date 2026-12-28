"""Unit tests for plugins/workflow/scripts/bash_segments.py (#1576)."""

from __future__ import annotations

import pytest
from conftest import load_tool

seg = load_tool("plugins/workflow/scripts/bash_segments.py")


def words(command: str) -> list[list[str]]:
    return [segment.words for segment in seg.split_commands(command)]


def writes(command: str) -> bool:
    return any(segment.writes_file for segment in seg.split_commands(command))


@pytest.mark.parametrize(
    ("command", "expected"),
    [
        ("", []),
        (" \t\n;\n", []),
        ("a b;c&&d||e|f&g\nh", [["a", "b"], *([c] for c in "cdefgh")]),
        ("a \\\n  b", [["a", "b"]]),
        ("a\\\nb", [["ab"]]),
        ("(a; b) | c", [["a"], ["b"], ["c"]]),
        # Quoting
        ("a 'b; c' \"d | e\"", [["a", "b; c", "d | e"]]),
        ("a x'b c'\"d e\"", [["a", "xb cd e"]]),
        (r'a "b \" ; c" d', [["a", 'b " ; c', "d"]]),
        (r"a b\;c \> d", [["a", "b;c", ">", "d"]]),
        (r"a $'it\'s; x' b", [["a", "it's; x", "b"]]),
        ('a $"b > c"', [["a", "b > c"]]),
        ("a '\\' b", [["a", "\\", "b"]]),
        ("a ${x#* > } b", [["a", "${x#* > }", "b"]]),
        ("a ${x:-${y} z} b", [["a", "${x:-${y} z}", "b"]]),
        (r"a ${x%'\'} b", [["a", "${x%\\}", "b"]]),
        ("a ${x:-$(b '}')} c", [["b", "}"], ["a", "${x:-$()}", "c"]]),
        # In a double-quoted ${...} an apostrophe is literal, a quote nests.
        ('a "${x:-"it\'s"}"; b', [["a", "${x:-it's}"], ["b"]]),
        ('a "${x:-\'}"; b', [["a", "${x:-'}"], ["b"]]),
        ('a "${x:-$(b)}"', [["b"], ["a", "${x:-$()}"]]),
        # Comments: an apostrophe in one must not open a quote.
        ("# don't\na", [["a"]]),
        ("a # b; c\nd", [["a"], ["d"]]),
        ("a b#c", [["a", "b#c"]]),
        ("a `b # c`; d", [["b"], ["a", "$()"], ["d"]]),
        ("a `b # c\nd`", [["b"], ["d"], ["a", "$()"]]),
        # Substitutions run too, and come before the command holding them.
        ("a $(b; c) d", [["b"], ["c"], ["a", "$()", "d"]]),
        ('a "x $(b "c d") y"', [["b", "c d"], ["a", "x $() y"]]),
        ("a $(b $(c))", [["c"], ["b", "$()"], ["a", "$()"]]),
        ("a $( (b) ) c", [["b"], ["a", "$()", "c"]]),
        ("a `b c` d", [["b", "c"], ["a", "$()", "d"]]),
        ('a "`b`" c', [["b"], ["a", "$()", "c"]]),
        # Backticks lose one level of backslashes before they are read.
        (r"a `b \`c\`` d", [["c"], ["b", "$()"], ["a", "$()", "d"]]),
        (r'a "`b \"c; d\"`"', [["b", "c; d"], ["a", "$()"]]),
        (r"a `b \"c; d\"`", [["b", '"c'], ['d"'], ["a", "$()"]]),
        (r"a `b '\$c' \d`", [["b", "$c", "d"], ["a", "$()"]]),
        ("a `b 'c` d; e", [["b", "c"], ["a", "$()", "d"], ["e"]]),
        ("a '$(b)'", [["a", "$(b)"]]),
        ("a <(b) >(c) d", [["b"], ["c"], ["a", "d"]]),
        # Arithmetic is not commands.
        ("a $((1 + (2 | 3))) b", [["a", "$(())", "b"]]),
        ("((i > 2)) && a", [["a"]]),
        ("(( (i) > (2) )) && a", [["a"]]),
        ("(( $(b; c) > `d` )) && a", [["b"], ["c"], ["d"], ["a"]]),
        ("a $((1 + $((2 + $(b))))) c", [["b"], ["a", "$(())", "c"]]),
        ("a $((1 + $(b ')' # (\n))) c", [["b", ")"], ["a", "$(())", "c"]]),
        # Without an adjacent `))` it is a subshell in another.
        ("(($(a); b) | c)", [["a"], ["$()"], ["b"], ["c"]]),
        ("((a) ); b", [["a"], ["b"]]),
        ("((a); (b)) | c", [["a"], ["b"], ["c"]]),
        ('((a "(" b) | c); d', [["a", "(", "b"], ["c"], ["d"]]),
        ("a $((b) | c)", [["b"], ["c"], ["a", "$()"]]),
        # The `)` of a case pattern does not close a substitution.
        (
            'a "$(case $x in b) c;; d) e;; esac)" f',
            [
                ["case", "$x", "in"],
                ["c"],
                ["e"],
                ["esac"],
                ["a", "$()", "f"],
            ],
        ),
        (
            "function f { case x in -a|--b) c;; esac }",
            [["function", "f", "{", "case", "x", "in"], ["c"], ["esac", "}"]],
        ),
        # `esac` as an argument does not end the case.
        (
            "a $(case x in b) c esac;; d) e;; esac) f",
            [
                ["case", "x", "in"],
                ["c", "esac"],
                ["e"],
                ["esac"],
                ["a", "$()", "f"],
            ],
        ),
        # Patterns are data, whatever ends the clause before them.
        (
            "case x in\n# don't\n (b | 'c)') d;; e) f;& g) h;;& *) i\nesac; j",
            [["case", "x", "in"], *([c] for c in ["d", "f", "h", "i", "esac", "j"])],
        ),
        (
            "a `case x in b) c;; esac`",
            [["case", "x", "in"], ["c"], ["esac"], ["a", "$()"]],
        ),
        ("case x in esac; a", [["case", "x", "in"], ["esac"], ["a"]]),
        (
            "a $(case x in b) case y in c) d;; esac;; e) f;; esac) g",
            [
                ["case", "x", "in"],
                ["case", "y", "in"],
                ["d"],
                ["esac"],
                ["f"],
                ["esac"],
                ["a", "$()", "g"],
            ],
        ),
        # Unterminated, and read only once.
        ("case x in $(a b)", [["case", "x", "in"], ["a", "b"]]),
        (
            "for case in b; do c; done",
            [["for", "case", "in", "b"], ["do", "c"], ["done"]],
        ),
        ("case x in esacs) a;; esac", [["case", "x", "in"], ["a"], ["esac"]]),
        ("a `case x in esac` b", [["case", "x", "in"], ["esac"], ["a", "$()", "b"]]),
        ("a case x in\nb) c", [["a", "case", "x", "in"], ["b"], ["c"]]),
        # Operators inside a test do not start a command.
        ("[[ x =~ (a|b) && c ]] | d", [[*"[[ x =~ ( a | b ) & & c ]]".split()], ["d"]]),
        ("[[ x ||\n $(a) ]]; b", [["a"], ["[[", "x", "|", "|", "$()", "]]"], ["b"]]),
        ("a $([[ (b) ]] && c) d", [[*"[[ ( b ) ]]".split()], ["c"], ["a", "$()", "d"]]),
        ("[[ a\n&& b\n]] && c", [[*"[[ a & & b ]]".split()], ["c"]]),
        # Array elements are data too.
        ("x=(a 'b)' # c)\n d); e", [["x="], ["e"]]),
        ("x=(# don't\n a#b); c", [["x="], ["c"]]),
        ("x=('' \"\" ')'); c", [["x="], ["c"]]),
        ("x=(''); c", [["x="], ["c"]]),
        ("x+=($(a) <(b) >(c)) d", [["a"], ["b"], ["c"], ["x+=", "d"]]),
        ("a $(b case) c", [["b", "case"], ["a", "$()", "c"]]),
        # Redirects leave no words behind.
        ("a 2>f b", [["a", "b"]]),
        ("a 2 >f", [["a", "2"]]),
        ("a <f b", [["a", "b"]]),
        ("a <<<'b c' d", [["a", "d"]]),
        ("a <<<x\nb\n\nc", [["a"], ["b"], ["c"]]),
        # Unterminated input is read to its end.
        ("a 'b", [["a", "b"]]),
        ('a "b', [["a", "b"]]),
        ("a $(b", [["b"], ["a", "$()"]]),
        ("a $((1", [["1"], ["a", "$()"]]),
        ("a ${b", [["a", "${b}"]]),
        ("a \\", [["a", ""]]),
        ("a >", [["a"]]),
    ],
)
def test_words(command, expected):
    assert words(command) == expected


@pytest.mark.parametrize(
    "command",
    [
        "a > f",
        "a >f",
        "a >> f",
        "a >| f",
        "a 2> f",
        "a &> f",
        "a &>> f",
        "a >& f",
        "a > '/dev/null x'",
        "a > $f",
        "a > $(b)",
        "> f",
        "a 2>/dev/null > f",
        "a > f 2>/dev/null",
        "(a) > f",
        "a $(b > f)",
        "a > \\\n f",
        "[[ x ]] > f",
        # Only the keyword starts a test, not an argument spelled like it.
        "a '[[' > f",
        "function f a [[ > f",
        "a [[ > f",
        "'[[' > f",
        "a `b # c` > f",
        "[[ (a > b) ]] > f",
        "(( $(b > f) ))",
    ],
)
def test_redirect_to_a_file_writes(command):
    assert writes(command)


@pytest.mark.parametrize(
    "command",
    [
        "a",
        "a > /dev/null",
        "a >/dev/null 2>&1",
        "a &>/dev/null",
        "a > /dev/stdout",
        "a > /dev/stderr",
        "a > /dev/tty",
        "a > /dev/fd/3",
        "a >&2",
        "a 2>&-",
        "a 3>&1-",
        "a $(b 2>/dev/null)",
        "a `b 2>/dev/null`",
        "a > >(b)",
        "a < f",
        "a <&3",
        "a <> f",
        "a '>' f",
        'a "x > f"',
        "a \\> f",
        "a # > f",
        "[[ a > b ]]",
        "if ! [[ a > b ]]; then c; fi",
        "[[ x && a > b ]]",
        "function f { [[ a > b ]]; }",
        "if a; then function f { [[ a > b ]]; }; fi",
        "time [[ a > b ]]",
        "time -p [[ a > b ]]",
        r'a "`b \"c > d\"`"',
        r'a "${x:-`b \"c > d\"`}"',
        r"a `b \\> f`",
        "[[ x &&\n a > b ]]",
        "[[ x\n&& a > b\n]]",
        "[[ ( a > b ) ]]",
        "[[ x && ((a > b) || c) ]] && d",
        "a $([[ (a > b) ]] && c) d",
        'a "${x:-"b > c"}"',
        "((a > b))",
        "a $((x >> 2))",
    ],
)
def test_not_a_file_write(command):
    assert not writes(command)


@pytest.mark.parametrize(
    ("command", "expected"),
    [
        ("a <<E\nb > c\nE\nd", [["a"], ["d"]]),
        ("a <<'E' | b\n$(c)\nE\nd", [["a"], ["b"], ["d"]]),
        ('a << "E"\nit\'s\nE\nd', [["a"], ["d"]]),
        ("a <<\\E\nb\nE\nd", [["a"], ["d"]]),
        # Only an exact line ends the body, and only <<- allows leading tabs.
        ("a <<E\nE x\n\tE\nE\nd", [["a"], ["d"]]),
        ("a <<-E\n\tb\n\tE\nd", [["a"], ["d"]]),
        ("a <<E <<F\nb\nE\nc\nF\nd", [["a"], ["d"]]),
        # The commit-message idiom: a quote in the body must not end the string.
        ('a "$(b <<\'E\'\nsay "hi; c\nE\n)"\nd', [["b"], ["a", "$()"], ["d"]]),
        # Inside a substitution the delimiter may touch the closing parenthesis.
        ("a $(b <<E\nc > d\nE) e\nf", [["b"], ["a", "$()", "e"], ["f"]]),
        ("a $(b <<-E\nc\n\tE)\nf", [["b"], ["a", "$()"], ["f"]]),
        ("a `b <<E\nc\nE`\nf", [["b"], ["a", "$()"], ["f"]]),
        # The line that opens a heredoc can also end a case clause or open an array.
        (
            "case x in a) b <<E;;\nc) d > e\nE\nf) g;; esac; h",
            [["case", "x", "in"], ["b"], ["g"], ["esac"], ["h"]],
        ),
        (
            "case x in a) b <<E;;\nc\nE\nesac\nd",
            [["case", "x", "in"], ["b"], ["esac"], ["d"]],
        ),
        ("a <<E; x=(b\nc) d > e\nE\n); f", [["a"], ["x="], ["f"]]),
        # A `((` that turns out to be two subshells is read twice, its heredoc once.
        (
            "((a $(b <<E)) | c)\nd\nE\nrm x\nb <<E\nd\nE\nf",
            [["b"], ["a", "$()"], ["c"], ["rm", "x"], ["b"], ["f"]],
        ),
        # `E)` ends one only inside a substitution.
        ("a <<E\nx $(b <<E\ny > z\nE)", [["a"], ["b"], ["x", "$()"]]),
        # A closed heredoc does not start again.
        ("a <<E\nb\nE\nc\nd\nE", [["a"], ["c"], ["d"], ["E"]]),
        # Without a delimiter line, `<<` was not a heredoc.
        ("a <<E\nb", [["a"], ["b"]]),
        ("let x<<=1\na", [["let", "x"], ["a"]]),
        ("a $[1<<2]\nb", [["a", "$[1"], ["b"]]),
        # Even a substitution that Bash would run.
        ("a <<E\n$(b > c)\nE", [["a"]]),
    ],
)
def test_heredoc_bodies_are_skipped(command, expected):
    assert words(command) == expected
    assert not writes(command)


@pytest.mark.parametrize(
    "keyword",
    "if,elif,while,until,then,else,do,!,{,time,time -p,coproc,function f {".split(","),
)
def test_a_keyword_can_precede_a_test_or_case(keyword):
    assert not writes(f"{keyword} [[ a > b ]]")
    assert words(f"a $({keyword} case x in b) c;; esac) d")[-1] == ["a", "$()", "d"]


def test_the_write_belongs_to_its_own_command():
    assert seg.split_commands("a > f; b") == [
        (["a"], True, True),
        (["b"], False, False),
    ]


@pytest.mark.parametrize(
    ("command", "writes_file", "hides_stdout"),
    [
        ("a >f", True, True),
        ("a 1>>f", True, True),
        ("a &>f", True, True),
        ("a >f 2>&1", True, True),
        ("a 2>f", True, False),
        ("a 2>&1", False, False),
        ("a >/dev/null", False, True),
        ("a &>/dev/null", False, True),
        ("a 2>/dev/null", False, False),
        ("a >/dev/stderr", False, False),
        ("a 3>f", True, False),
        ("a 3>/dev/null", False, False),
        # A descriptor belongs to one redirect only.
        ("a 2>e >f", True, True),
        ("a 0<i >f", True, True),
    ],
)
def test_where_stdout_goes(command, writes_file, hides_stdout):
    assert seg.split_commands(command) == [(["a"], writes_file, hides_stdout)]


@pytest.mark.parametrize("opener", ["$(", "$((", "(( $(", "( ", "<(", "a ${x:-", '"$('])
def test_deep_nesting_does_not_overflow_the_stack(opener):
    # What precedes the deep part is still reported.
    assert ["first"] in words("first; " + opener * 5000)


# Each once took time that doubled per level or grew with the square of the length.
@pytest.mark.parametrize("opener", ["case x in $(", "case x in ", "((a) ("])
def test_repeated_unterminated_openers_are_not_reread(opener):
    segments = seg.split_commands(opener * 40)
    assert 0 < len(segments) <= 80


def test_heredocs_without_an_end_are_searched_for_a_limited_number_of_times(
    monkeypatch,
):
    lines_read = 0
    find_or_end = seg._Scanner.find_or_end

    def counted(*args):
        nonlocal lines_read
        lines_read += 1
        return find_or_end(*args)

    monkeypatch.setattr(seg._Scanner, "find_or_end", counted)
    assert len(words("".join(f"a <<E{i}\n" for i in range(500)))) == 500
    assert lines_read <= 500 * seg.MAX_UNCLOSED


def test_ordinary_nesting_is_read_to_the_bottom():
    assert ["rm", "x"] in words("a $(" * 40 + "rm x" + ")" * 40)


def test_backticks_count_toward_the_depth_limit():
    def nested(levels, inner):
        return words("a $(" * levels + inner + ")" * levels)

    assert ["b"] in nested(seg.MAX_DEPTH - 1, "`b`")
    assert ["b"] not in nested(seg.MAX_DEPTH, "`b`")
    assert ["c"] in nested(seg.MAX_DEPTH - 2, "`b $(c)`")
    assert ["c"] not in nested(seg.MAX_DEPTH - 1, "`b $(c)`")


def test_the_words_before_a_keyword_are_not_reread(monkeypatch):
    class Counted(frozenset):
        lookups = 0

        def __contains__(self, word):
            Counted.lookups += 1
            return super().__contains__(word)

    monkeypatch.setattr(seg, "BEFORE_KEYWORD", Counted(seg.BEFORE_KEYWORD))
    seg.split_commands("function case " * 500)
    assert 0 < Counted.lookups <= 1000


@pytest.mark.parametrize("sibling", ["$(b)", "`b`", "${x}", '"${x}"', "<(b)", "$((1))"])
def test_the_depth_limit_counts_nesting_not_siblings(sibling):
    assert writes("a " + f"{sibling} " * 60 + "> f")
