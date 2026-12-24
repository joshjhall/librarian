"""Unit tests for plugins/workflow/scripts/tracks_body.py (#1646)."""

from __future__ import annotations

import pytest
from conftest import load_tool

tb = load_tool("plugins/workflow/scripts/tracks_body.py")


@pytest.mark.parametrize(
    ("body", "source"),
    [
        ("Follow-up to #1585.", 1585),
        ("follow up of #7", 7),
        ("Deferred from PR #1628 (review cycle 0, finding 1).", 1628),
        ("Found while shipping #1611 (PR #1613).", 1611),
        ("Found in the pre-PR review of #1587.", 1587),
        ("Refs #12", 12),
        # The clearer phrase wins, wherever it stands.
        ("Refs #12\nFollow-up to #13", 13),
        ("Related: #1626, #1058", None),
        (f"Refs #{'9' * 5000}", None),
        ("Follow-up of #0\nRefs #0", None),
        ("It was found. Later #4 broke", None),
        ("_Follow-up of #5_", 5),
        ("**Follow-up of** #5", 5),
        ("Follow-up of **#5**", 5),
        ("***Follow-up*** to __PR__ _#5_", 5),
        ("* **Deferred from** PR *#5*", 5),
        ("Deferred **from #5**", 5),
        ("**Found while** shipping __#5__", 5),
        ("_Found_ in the review of #5", 5),
        ("**Refs** #5", 5),
        ("**Refs:** #5", 5),
        ("**Refs**: #5", 5),
        ("_Refs: PR #5_", 5),
        ("Refs #12\n**Follow-up to** #13", 13),
        ("`x` **Follow-up of** #5 `y`", 5),
        ("Refs #5**now**", 5),
        # A phrase that starts right after a word is still a phrase.
        ("note**Follow-up of #5**", 5),
        ("note**Follow-up of** #5", 5),
        ("note**Deferred from #5**", 5),
        ("note**Found in #5**", 5),
        ("note**Refs #5**", 5),
        # A stray backtick opens no code span, and pairs with none in another block.
        ("a ` stray **Follow-up of** #5", 5),
        ("a ` stray\n\n**Follow-up of** #5\n\nanother ` stray", 5),
        ("```\na\n\nb\n```\n**Follow-up of** #5\n```\nc\n```", 5),
        # Nor does a run of backticks pair with a run of another length.
        ("``x **Follow-up of** #5 `", 5),
        ("`x **Follow-up of** #5 ``", 5),
        # A code span that wraps ends on the next line, and hides nothing after it.
        ("Run `git log\n--oneline`. **Follow-up of** #5, see `x`.", 5),
        ("> Run `git log\n> --oneline`. Follow-up of **#5**, see `x`.", 5),
        ("Run `git log\n**Follow-up of** #5` first", None),
        # Nor does an escaped one. An escaped backslash leaves the backtick alone.
        (r"\` **Follow-up of** #5 `x`", 5),
        (r"\\`**Follow-up of** #5`", None),
        # Marks inside a word or a code span are not emphasis around a phrase.
        ("cross*refs* #5", None),
        ("cross**refs** #5", None),
        ("cross*refs:* #5", None),
        ("pro*found* in #5", None),
        ("note**Refs** #5", None),
        ("cross_refs_ #5", None),
        ("Follow-up of #5_x", None),
        ("`**Follow-up of** #5`", None),
        ("``_Refs_ ` #5``", None),
        ("`Follow-up of *#5*`", None),
        # Either half of a spaced or hyphenated phrase may carry the marks.
        ("**Follow** up of #5", 5),
        ("Follow **up** of #5", 5),
        ("_Follow_ _up_ to #5", 5),
        ("**Follow**-up of #5", 5),
        ("**Follow**-**up** from #5", 5),
        ("**Follow**\nup of #5", 5),
        ("**Follow**\r\nup of #5", 5),
        ("They follow\n\nup of #5", None),
        ("", None),
    ],
)
def test_body_source(body, source):
    assert tb.body_source(body) == source


@pytest.mark.parametrize(
    "between",
    [
        "\n\n",
        "\r\n\r\n",
        "\n- ",
        "\n+ ",
        "\n* ",
        "\n2. ",
        "\n2) ",
        "\n-\n",
        "\n## ",
        "\n## heading\n",
        "\n***\n",
        "\n_ _ _\n",
        "\n---\n",
        "\r\n---\r\n",
        "\n===\n",
        "\n| ",
        "\n| cell |\n",
        "\n```\n",
        "\n~~~\n",
        "\n> ",
        "\n>\n> ",
        "\n<details>",
        "\n</DIV>\n",
        "\n<!-- note -->\n",
    ],
)
def test_no_code_span_crosses_into_a_new_block(between):
    assert tb.body_source(f"a ` stray{between}**Follow-up of** #5, see `x`") == 5
    assert tb.body_deps(f"a ` stray{between}**Blocked by** #5, see `x`") == {5}


@pytest.mark.parametrize("line", ["## a ` b", "| a ` b |", "<!-- a ` b -->", "``` a"])
def test_no_code_span_leaves_a_one_line_block(line):
    assert tb.body_deps(f"{line}\n**Blocked by** #5, see `x` or ``` y") == {5}


@pytest.mark.parametrize(
    "fenced",
    [
        "```\n{}\n```",
        "~~~\n{}\n~~~",
        "```md\n\n{}\n\n```\n",
        "```\r\n{}\r\n```\r\n",
        "````\n```\n{}\n```\n````",
        "```\n~~~\n{}\n```",
        "```\n> ```\n{}\n```",
        "``` a\n``` b\n{}\n`````",
        "text\n  ```\n  {}\n  ```",
        "> ```\n> {}\n> ```",
        "> ```\n> {}\n\ntext",
        "- ```\n  {}\n  ```",
        "1. a\n2. ```\n\n   {}\ntext",
        "1) ```\n   {}\n   ```",
        "+ ```\n  {}\n  ```",
        "* ```\n  {}\n  ```",
        "- - ```\n    {}\n    ```",
        "- - \n    ```\n    {}\n    ```",
        "- a\n\n     ```\n     {}\n     ```",
        # A mark indented by four spaces does not close it.
        "```\n    ```\n{}\n```",
        "- a\n\n  ```\n  {}\n  ```",
        "- a\n\ntext\n\n  ```\n{}\n  ```",
        # A quote after a list is not in it, with or without a space after its mark.
        "- x\n> ```\n>{}\n> ```",
        "- x\n> ```\n> {}\n> ```",
        "- a\n  - b\n\n  ```\n  {}\n  ```",
        "- a\n  > q\n\n  ```\n  {}\n  ```",
        "- > ```\n  > {}\n  > ```",
        "> - a\n>\n>   ```\n>   {}\n>   ```",
        "-\ta\n\n\t```\n\t{}\n\t```",
        # A rule is not a list, so the fence under it is in no list item.
        "- - -\n\n  ```\n{}\n  ```",
        "Title\n-\n  ```\n{}\n  ```",
        "* * *\r\n  ```\r\n{}\r\n  ```",
        "> - - -\n>   ```\n> {}\n>   ```",
    ],
)
@pytest.mark.parametrize("mark", ["", "**"])
def test_a_phrase_in_a_fenced_block_is_not_read(fenced, mark):
    body = fenced.format(f"{mark}Follow-up of{mark} #5")
    assert tb.body_source(body) is None
    assert tb.body_source(f"{body}\nRefs #6") == 6
    body = fenced.format(f"{mark}Blocked by{mark} #5")
    assert tb.body_deps(body) == set()
    assert tb.body_deps(f"{body}\nBlocked by #6") == {6}


@pytest.mark.parametrize("span", ["`{}`", "``{} ` x``", "`a\n{}`", "**`{}`**"])
def test_a_phrase_in_a_code_span_is_not_read(span):
    assert tb.body_source(span.format("Follow-up of #5")) is None
    assert tb.body_source(span.format("Follow-up of #5") + " Refs #6") == 6
    assert tb.body_deps(span.format("Blocked by #5")) == set()
    assert tb.body_deps(span.format("Blocked by #5") + " Blocked by #6") == {6}


@pytest.mark.parametrize(
    "before", ["a ` stray\n\n", "a ` stray ", "```\na\n\n", "~~~\n", r"\` a "]
)
def test_stray_code_marks_hide_no_plain_phrase(before):
    assert tb.body_source(f"{before}Follow-up of #5\n\nsee `x`") == 5
    assert tb.body_deps(f"{before}Blocked by #5\n\nsee `x`") == {5}


@pytest.mark.parametrize("phrase", ["Follow-up of", "Follow-up to", "Deferred from"])
@pytest.mark.parametrize(
    "form", ["{}: #5", "{}: PR #5", "**{}**: #5", "**{}:** #5", "_{}_: #5", "*{}: #5*"]
)
def test_a_source_phrase_may_end_in_a_colon(phrase, form):
    assert tb.body_source(form.format(phrase)) == 5


@pytest.mark.parametrize("words", [("Blocked", "by"), ("Depends", "on")])
@pytest.mark.parametrize(
    ("form", "deps"),
    [
        ("**{}** {} #5", {5}),
        ("{} **{}** #5", {5}),
        ("_{}_ _{}_: #5", {5}),
        ("**{}**-{} #5", {5}),
        ("{}-**{}** #5", {5}),
        ("**{}**-**{}** #5", {5}),
        ("**{}**\n{} #5", {5}),
        ("**{}**\r\n{} #5", {5}),
        ("{}\n\n{} #5", set()),
        ("**{}**\r\n\r\n**{}** #5", set()),
        ("{}\n- {} #5", set()),
        ("{}{} #5", set()),
    ],
)
def test_either_word_of_a_dependency_may_be_marked(words, form, deps):
    assert tb.body_deps(form.format(*words)) == deps


def test_code_beside_a_phrase_does_not_change_it():
    assert tb.body_source("Found while running `a b` for #5") == 5
    assert tb.body_source("Found in `x.py`, not #5") is None
    assert tb.body_source("Found in `#5`") is None
    assert tb.body_source("Found while running `grep #` for #5") == 5
    assert tb.body_source("`found in` #5") is None
    assert tb.body_deps("Blocked by #1, `#2`, #3") == {1}
    assert tb.body_deps("Blocked by:\n- #1\n```\nx\n```\n- #2") == {1}


@pytest.mark.parametrize(
    "before",
    [
        "```",  # never closed
        "~~~\na\n```",  # another mark does not close it
        "````\na\n```",  # nor does a shorter run
        "```\na\n``` b",  # nor does one with text after it
        "``` a ` b\n",  # no fence: its info string has a backtick
        "``\na\n``",
        "```\na\n```\n```\nb\n```",
        "> ```\n> a\n",  # ends with its quote
        "- ```\n  a\n",  # ends with its list item
    ],
)
def test_a_fence_hides_nothing_after_it(before):
    assert tb.body_source(f"{before}\n**Follow-up of** #5") == 5
    assert tb.body_deps(f"{before}\n**Blocked by** #5") == {5}


@pytest.mark.parametrize(
    "before",
    [
        "> ```\n> a\n",
        "- ```\n  a\n",
        "- x\n\n  ```\n  a\n",
        "``` a ` b\n",
        # Under a nested list, the fence is still in the outer item.
        "- a\n  - b\n\n  ```\n  x",
        "- a\n  > q\n\n  ```\n  x",
        "> - a\n>\n>   ```\n>   x\n>",
        "1) ```\n   a\n",
        "- \n  ```\n  a\n",
        "- \r\n  ```\r\n  a\r\n",
        "- - ```\n    a\n  b\n",
        # Indented by four spaces, a mark is code: it opens nothing.
        "a\n\n    ```\n",
        "a\n\n    ~~~\n",
        "-     ```\n",
        # Five spaces after a list mark are one space and then code.
        "-     x\n\n  ```\n  a\n",
    ],
)
def test_a_later_fence_does_not_pair_with_an_ended_one(before):
    after = "#5\n\n```\nb\n```"
    assert tb.body_source(f"{before}\n**Follow-up of** {after}") == 5
    assert tb.body_deps(f"{before}\n**Blocked by** {after}") == {5}


@pytest.mark.parametrize("item", ["1. ```\n   x", "1) ```\n   x", "-   ```\n    x"])
def test_a_line_indented_less_than_the_item_text_ends_its_fence(item):
    assert tb.body_source(f"{item}\n  Follow-up of #5\n   ```") == 5
    assert tb.body_deps(f"{item}\n  Blocked by #5\n   ```") == {5}


@pytest.mark.parametrize(("depth", "source"), [(20, None), (21, 5)])
def test_a_fence_nested_too_deep_is_read_as_text(depth, source):
    quote = ">" * depth
    body = f"{quote} ```\n{quote} Follow-up of #5\n{quote} ```"
    assert tb.body_source(body) == source


@pytest.mark.parametrize(
    "body", ["a\n\n    - ```\n      {}\n\nb", "> ```\n    > {}\n\nb"]
)
def test_a_container_mark_indented_as_code_opens_nothing(body):
    assert tb.body_source(body.format("Follow-up of #5")) == 5


def test_a_later_fence_does_not_pair_with_one_under_a_rule():
    body = "- - -\n\n  ```\nx\n  ```\n\nBlocked by #6\n\n```\ny\n```"
    assert tb.body_deps(body) == {6}


def test_no_fence_is_read_after_an_unclosed_one():
    body = "```\na\n\n~~~\n**Follow-up of** #5\n~~~"
    assert tb.body_source(body) == 5


@pytest.mark.parametrize("wrap", ["\n", "\r\n", "\n  ", "\n#", "\n<b>", "\n**b** "])
def test_a_code_span_wraps_inside_a_block(wrap):
    text = f"Run `git log{wrap}--oneline`. **Blocked by** #5, see `x`."
    assert tb.body_deps(text) == {5}
    assert tb.body_deps(f"Run `git log{wrap}**Blocked by** #5` first") == set()


@pytest.mark.parametrize(
    ("body", "deps"),
    [
        ("Blocked by #1 and #2, #3", {1, 2, 3}),
        ("depends-on: #4\nDepends on #5", {4, 5}),
        ("Depends on the weather, see #6", set()),
        ("Related: #7", set()),
        ("**Blocked by:** #5", {5}),
        ("**Depends on**: **#5**, #6", {5, 6}),
        ("_Blocked by_ #5", {5}),
        ("## Depends on\n\n- #5\n- [ ] #6 (also #7)\n\nText #8", {5, 6}),
        ("Blocked by:\r\n* #5\r\n2. #6, #7\r\n- see #8", {5, 6, 7}),
        ("Blocked by:\n#5", {5}),
        ("Depends on #5\n- #6 is a sibling", {5}),
        ("unblocked by #5", set()),
        ("Depends on:\n- #5\n\n#6 was the first report", {5}),
        ("Depends on:\n- #5\n\n- #6\n#7", {5, 6, 7}),
        ("Blocked by:\n- #5 depends on\n- #6\n\nDepends on:\n- #7", {5, 6, 7}),
        ("Blocked by:\n- #5 depends on #8\n- #6", {5, 6, 8}),
        ("Depends on:\n- #1,\n- #2,\r\n- #3\n", {1, 2, 3}),
        ("Depends on:\n- #1,\n  #2\n- #3", {1, 2, 3}),
        ("Depends on:\n- #1,\n\n#2 was the first report", {1}),
        ("Depends on:\n- #1,\n  and #2\n- #3", {1, 2, 3}),
        ("Depends on:\n- #1 and\n  #2\n- #3", {1, 2, 3}),
        ("Depends on:\n- #1\n  and #2\n- #3", {1, 2, 3}),
        ("Blocked by #1,\n\n#2 was the first report", {1}),
        ("Blocked by #1,\r\n\r\n#2 was the first report", {1}),
        ("Blocked by #1,\n#2 and\n#3\nand #4", {1, 2, 3, 4}),
        ("Blocked by #1,\n- #2,\n- #3", {1, 2, 3}),
        ("Blocked by #1 and\n- #2\n- #3", {1, 2, 3}),
        ("Blocked by #1, and\r\n- #2", {1, 2}),
        ("**Blocked by #1,**\n- #2", {1, 2}),
        ("**Blocked by #1 and**\n\n* #2", {1, 2}),
        ("Blocked by **#1**, **and**\n#2", {1, 2}),
        ("Blocked by #1 and\n\n#2 was the first report", {1}),
        ("Blocked by #1 and\n- see #2", {1}),
        ("**Blocked by #1**\n- #2 is a sibling", {1}),
        ("Blocked by #1,,\n- #2", {1, 2}),
        ("Blocked by #1 and see #2", {1}),
        ("__Blocked by #1 and__\n- #2", {1, 2}),
        ("_Blocked by #1, and_\n- #2", {1, 2}),
        ("Blocked by #1 _and_\n- #2", {1, 2}),
        ("Blocked by #1 _and_ #2", {1, 2}),
        ("note**Blocked by** #1", {1}),
        ("* **Blocked by:**\n  * __#1__\n  * [ ] *#2*", {1, 2}),
        ("Blocked by #1_x and #2", set()),
        ("`**Blocked by** #1`", set()),
        ("Run `git log\n--oneline` first. **Blocked by** #1, see `x`.", {1}),
        (r"\` **Blocked by** #1 `x`", {1}),
        # A rule ends the list, whatever marks draw it.
        ("Blocked by:\n- #1\n***\n- #2", {1}),
        ("Blocked by:\r\n- #1\r\n\r\n___\r\n\r\n- #2", {1}),
        ("Blocked by:\n- #1\n * * * \n- #2", {1}),
        ("Blocked by:\n- #1\n_ _ _\n- #2", {1}),
        ("Blocked by:\n- #1\n---\n- #2", {1}),
        ("Blocked by #1,\n***\n- #2", {1}),
        ("Depends on #0, #5", {5}),
        (f"Depends on #{'9' * 5000}", set()),
    ],
)
def test_body_deps(body, deps):
    assert tb.body_deps(body) == deps


def test_body_paths():
    body = (
        "`plugins/workflow/scripts/ci-wait.sh:12` and/or ci-full-run.sh, "
        "under tests/golem-scripts/, never plugins/ alone. "
        "See https://github.com/o/r/blob/main/x.py for v0.23.0."
    )
    assert tb.body_paths(body) == {
        "plugins/workflow/scripts/ci-wait.sh",
        "ci-full-run.sh",
        "tests/golem-scripts/",
    }


@pytest.mark.parametrize(
    ("a", "b", "hit"),
    [
        ("x.sh", "dir/x.sh", 1),
        ("ax.sh", "dir/x.sh", 0),
        ("a/b/", "a/b/c.py", 1),
        ("a/b/", "a/bc/c.py", 0),
        ("a/x.sh", "b/x.sh", 0),
    ],
)
def test_overlap(a, b, hit):
    assert tb.overlap(frozenset({a}), frozenset({b})) == hit
    assert tb.overlap(frozenset({b}), frozenset({a})) == hit
