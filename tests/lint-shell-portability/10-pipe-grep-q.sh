# shellcheck shell=bash
# Shell portability gate fragment (#1864), sourced by
# tests/lint-shell-portability.sh, which dispatches the tests defined here.
#
# Check 5 — `… | grep -q` under `set -o pipefail` (#928). `grep -q` exits the
# INSTANT it matches, closing the read end while the upstream is still writing.
# The writer takes SIGPIPE and dies 141, and `pipefail` promotes that to a
# pipeline FAILURE — so a membership test reports "not found" precisely BECAUSE
# the item was found. The verdict is inverted, not merely lost.
#
# WHY IT NEEDS A GATE RATHER THAN A ONE-TIME SWEEP: it is SIZE-dependent, not
# logic-dependent. While the upstream write fits the ~64KB pipe buffer the writer
# finishes before grep exits, nothing is signalled, and the site passes forever.
# It arms only once the data grows past the buffer — a data-growth event nobody
# associates with a test change. Measured on this repo's CI host (match on line
# 1, 20 runs): 0/20 false FAILs at ~24KB upstream, 20/20 at ~1.3MB, and 0/20 for
# the here-string rewrite at the same size.
#
# The tell is a SELF-CONTRADICTING message: #709 printed `no scanner emits
# 'command-injection'` directly above an evidence line listing command-injection
# as emitted. Because it is rare, the usual disposition is worse than a miss — a
# one-off red gets re-run, comes back green, and is filed as flake.
#
# A NEGATED site (`! printf … | grep -q`) fails in the UNSAFE direction: the real
# match reports failure, `!` flips it to success, and the assertion PASSES while
# the forbidden thing is present. 28 of the sites #928 swept were this shape.
#
# Portable replacement: a here-string — `command grep -qx "$needle" <<<"$hay"` —
# which has no writer process and no pipe status at all.
#
# NOT A BLANKET BAN, because some pipelines have a genuine upstream whose failure
# SHOULD propagate (`git worktree list | grep -q`, `find -print -quit | grep -q`).
# Those carry `# lint-allow-pipe-grep-q: <reason>` stating why the exit status is
# wanted. The reason is REQUIRED and enforced — a bare marker does not exempt.
#
# CONTINUATION-AWARE, unlike checks 1-3. Six of #928's sites put the upstream and
# the `grep -q` on separate lines (upstream ending in `|`). A per-line scanner
# would silently miss exactly those, and under-covering without saying so is the
# failure mode this file exists to prevent — so the scan carries the pending-pipe
# state across lines and reports the violation at the `grep -q` line.

# --- `… | grep -q` under pipefail ban (#928) -------------------------------------
# See "Check 5" in the header for the mechanism, the measured size-dependence,
# and why the exemption exists. Two regexes, because the shape spans lines:
#
#   PIPEQ_RE      the whole pipeline on ONE line — something, a pipe, a `grep -q`
#   PIPEQ_HEAD_RE a `grep -q` STARTING a line, for the continuation case where
#                 the upstream ended in a trailing `|`
#
# `-[A-Za-z]*q` matches the flag bundled anywhere (`-q`, `-qx`, `-qxF`, `-Eq`),
# which is how the sites in this tree are actually spelled.
PIPEQ_GREP='(command[[:space:]]+)?(grep|egrep|fgrep)[[:space:]]+(-[A-Za-z]*[[:space:]]+)*-[A-Za-z]*q'
PIPEQ_RE="\|[[:space:]]*${PIPEQ_GREP}"
PIPEQ_HEAD_RE="^[[:space:]]*${PIPEQ_GREP}"

# scan_file_pipe_grep_q <path> — populate CUR_PIPEQ_VIOLATIONS with
# `line N: <code>` for each `… | grep -q` pipeline (empty when clean).
#
# CONTINUATION STATE: `pending_pipe` is set when a line ends in a bare `|` and is
# consumed by the next non-blank line. That is what makes the multi-line spelling
# visible; without it the six sites #928 found spanning two lines would read as
# clean forever.
CUR_PIPEQ_VIOLATIONS=""
scan_file_pipe_grep_q() {
    local file="$1"
    CUR_PIPEQ_VIOLATIONS=""
    local lineno=0 line code pending_pipe=0 hit
    while IFS= read -r line || [ -n "$line" ]; do
        lineno=$((lineno + 1))
        code="$line"
        # A whole-line comment neither violates nor breaks a pending pipe:
        # `cmd |` followed by a comment line then `grep -q` is still ONE
        # pipeline, so the state deliberately survives.
        #
        # INDENTATION-TOLERANT, and that is load-bearing (#928 review). A bare
        # `\#*` match only catches a comment at column 0, but this repo indents
        # its comments 4 spaces. An indented comment then fell through to the
        # trailing-comment strip below, was reduced to pure whitespace, failed
        # the `*[![:space:]]*` test in the continuation recompute, and SILENTLY
        # cleared `pending_pipe` — so a commented multi-line pipeline read as
        # clean while the header claimed it was covered. Strip leading
        # whitespace before testing for the `#`.
        case "${code#"${code%%[![:space:]]*}"}" in
            \#*) continue ;;
        esac
        code="${code%%[[:space:]]#*}"
        # An explicit `# lint-allow-pipe-grep-q: <reason>` marker exempts a line
        # whose upstream has a genuine failure that SHOULD propagate. The reason
        # is REQUIRED and enforced, not merely requested — a bare
        # `lint-allow-pipe-grep-q:` with nothing after the colon does NOT exempt,
        # so an exemption can never be taken silently. `*[![:space:]]*` demands
        # at least one non-whitespace character in the tail.
        # SCOPED TO THE COMMENT, not the raw line (#928 cycle-2 review). Testing
        # `$line` would exempt a genuine violation whose grep SEARCH STRING
        # merely contains the marker text — verified: a real
        # `printf … | grep -q "lint-allow-pipe-grep-q: fake reason"` went
        # silently unflagged. That is a gate bypass reachable from ordinary
        # content, so the match runs against the trailing-comment tail only.
        # (`$line` still, not `$code`: the strip above removed that tail.)
        #
        # The `#`-PRESENCE GUARD IS REQUIRED, not belt-and-braces: with no `#`
        # on the line, `${line#*[[:space:]]#}` strips nothing and returns the
        # WHOLE line — so the scoped match would silently degrade back to the
        # raw-line match it replaces, and the bypass would still work. Confirm
        # a comment exists first, then test only its tail.
        case "$line" in
            *[[:space:]]\#*)
                case "${line#*[[:space:]]\#}" in
                    *"lint-allow-pipe-grep-q:"*[![:space:]]*)
                        pending_pipe=0
                        continue
                        ;;
                esac
                ;;
        esac
        # Cheap bash prefilter before any subprocess. This scan runs over the
        # whole corpus on every pre-push, and the overwhelming majority of lines
        # contain neither a pipe nor a grep; `case` is a builtin, so the grep
        # below runs only on candidate lines. Same precedent as check 3.
        hit=0
        case "$code" in
            *'|'*grep*) hit=1 ;;
        esac
        if [ "$hit" -eq 1 ] && command grep -qE "$PIPEQ_RE" <<<"$code"; then
            CUR_PIPEQ_VIOLATIONS+="line ${lineno}: ${code#"${code%%[![:space:]]*}"}"$'\n'
        elif [ "$pending_pipe" -eq 1 ]; then
            case "$code" in
                *grep*)
                    if command grep -qE "$PIPEQ_HEAD_RE" <<<"$code"; then
                        CUR_PIPEQ_VIOLATIONS+="line ${lineno}: ${code#"${code%%[![:space:]]*}"}"$'\n'
                    fi
                    ;;
            esac
        fi
        # Recompute the continuation state from THIS line: does it end in a bare
        # `|`? A `||` is a control operator, not a pipe, so it must not arm the
        # continuation — hence the `||` arm, which must come first. Builtins only:
        # this runs for every line of code, and a grep here was most of the
        # scanner's time (#1861).
        pending_pipe=0
        case "${code%"${code##*[![:space:]]}"}" in
            *'||') ;;
            *'|') pending_pipe=1 ;;
        esac
    done <"$file"
}

# Per-file test body for the `| grep -q` ban (reads CUR_FILE).
test_file_no_pipe_grep_q() {
    scan_file_pipe_grep_q "$CUR_FILE"
    assert_equals "" "$CUR_PIPEQ_VIOLATIONS" \
        "$(command basename "$CUR_FILE") must not pipe into \`grep -q\` under pipefail — a SUCCESSFUL match SIGPIPEs the writer and inverts the verdict; use a here-string (#928)"
}

# Negative case: scan_file_pipe_grep_q must fire on every spelling of the shape
# — including the MULTI-LINE one, which is the whole reason the scanner carries
# continuation state — and must not fire on the here-string rewrite, on a
# properly-reasoned exemption, or on a `||` control operator.
#
# The multi-line assertions are the load-bearing ones. A per-line scanner passes
# every other case in this fixture while silently missing the six real sites that
# span two lines; without `multiline_hit`/`multiline_cmd_hit` a later
# "simplification" back to a single-line regex would go green.
test_negative_case_pipe_grep_q_fires() {
    local tmp
    tmp="$(command mktemp -d)" || {
        skip_test "mktemp unavailable"
        return 0
    }
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN

    command cat >"$tmp/pipeq.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if printf '%s\n' "$hay" | grep -q "$n"; then plain_hit=1; fi
if printf '%s\n' "$hay" | command grep -qx "$n"; then cmd_hit=1; fi
if ! printf '%s\n' "$hay" | command grep -qxF "$n"; then negated_hit=1; fi
if printf '%s\n' "$hay" | command grep -Eq "$n"; then flagorder_hit=1; fi
if locale -a 2>/dev/null | command grep -qixF "$c"; then locale_hit=1; fi
if git worktree list --porcelain | command grep -qx "w $r"; then git_hit=1; fi
multiline_hit="$(printf '%s\n' "$hay" |
    grep -q "$n")"
multiline_cmd_hit="$(command printf '%s\n' "$hay" |
    command grep -qxF "$n")"
multiline_indented_comment_hit="$(printf '%s\n' "$hay" |
    # an INDENTED comment between the pipe and its grep (#928 review)
    grep -q "$n")"
multiline_col0_comment_hit="$(printf '%s\n' "$hay" |
# a column-0 comment between the pipe and its grep
    grep -q "$n")"
if command grep -qx "$n" <<<"$hay"; then ok_herestring=1; fi
if command grep -qx "$n" "$file"; then ok_directfile=1; fi
if printf '%s\n' "$hay" | command grep -c "$n"; then ok_notquiet=1; fi
if git worktree list | command grep -qx "w"; then ok_marked=1; fi  # lint-allow-pipe-grep-q: upstream failure must propagate
if git worktree list | command grep -qx "w"; then bareMarker_hit=1; fi  # lint-allow-pipe-grep-q:
ok_orlist=1 ||
    command grep -qx "$n" <<<"$orlist_hay"
printf '%s' "$hay" | command grep -q "lint-allow-pipe-grep-q: fake" && strBypass_hit=1
# a prose comment naming printf | grep -q is commentpipeq_ok
EOF

    # The whitespace-only-reason fixture is appended with printf, NOT written in
    # the heredoc above: its trailing spaces are the whole point, and a heredoc
    # line ending in whitespace is silently stripped by formatters/editors —
    # leaving a fixture byte-identical to the bare-marker one, which would test
    # nothing while looking like it did. (Same reasoning as check 3's.)
    command printf '%s\n' \
        "if git worktree list | command grep -qx \"w\"; then wsMarker_hit=1; fi  # lint-allow-pipe-grep-q:   " \
        >>"$tmp/pipeq.sh"
    # Whitespace after the pipe, by printf for the same reason.
    command printf '%s\n' "command cat f |   " '    grep -q "$trailing_ws_hit"' >>"$tmp/pipeq.sh"

    scan_file_pipe_grep_q "$tmp/pipeq.sh"

    assert_not_empty "$CUR_PIPEQ_VIOLATIONS" "scan_file_pipe_grep_q flags the shape (violation branch fires)"
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "plain_hit" 'a bare `| grep -q` is flagged'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "cmd_hit" 'a `| command grep -qx` is flagged'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "negated_hit" 'a NEGATED site is flagged (fails in the unsafe direction)'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "flagorder_hit" '`grep -Eq` (q not first in the bundle) is flagged'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "locale_hit" 'a `locale -a | command grep -qixF` is flagged'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "git_hit" 'an UNMARKED genuine-upstream pipeline is flagged (the marker is what exempts)'
    # The continuation arm. These two lines carry no pipe of their own — only the
    # scanner's pending-pipe state can reach them.
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "grep -q \"\$n\")" 'a MULTI-LINE pipeline is flagged (continuation state)'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "command grep -qxF \"\$n\")" 'a MULTI-LINE `command grep` pipeline is flagged'
    # A comment BETWEEN the pipe and its grep must not break the continuation.
    # The indented case is the one that regressed (#928 review): a column-0-only
    # comment test passes against the buggy scanner, so it cannot stand alone.
    # The scanner reports the `grep -q` LINE, not the assignment it feeds, so
    # these assert the flagged line numbers (15 and 18 in the fixture) rather
    # than the variable names. Asserting the name would silently pass on a
    # scanner that never fired at all, since the name appears in the fixture
    # regardless.
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "line 15: " \
        'an INDENTED comment between the pipe and its grep does NOT break the continuation'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "line 18: " \
        'a column-0 comment between the pipe and its grep does NOT break the continuation'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "trailing_ws_hit" \
        'whitespace after the pipe does NOT break the continuation'
    # Allowed forms must NOT surface.
    assert_not_contains "$CUR_PIPEQ_VIOLATIONS" "ok_herestring" 'the here-string rewrite is NOT flagged'
    assert_not_contains "$CUR_PIPEQ_VIOLATIONS" "ok_directfile" 'grep reading a file directly is NOT flagged'
    assert_not_contains "$CUR_PIPEQ_VIOLATIONS" "ok_notquiet" 'a pipe into a NON-quiet grep is NOT flagged (it reads all input)'
    assert_not_contains "$CUR_PIPEQ_VIOLATIONS" "ok_marked" 'a reasoned lint-allow-pipe-grep-q line is NOT flagged'
    # `||` is a control operator, not a pipe: it must not arm the continuation,
    # or every `x ||`-continued line followed by a grep would false-positive.
    # The token is on the grep line, which is the line a false positive reports.
    assert_not_contains "$CUR_PIPEQ_VIOLATIONS" "orlist_hay" '`||` does NOT arm the continuation state'
    # The reason is enforced, not just documented: a marker with an empty tail
    # must NOT buy an exemption, or the escape hatch becomes a silent one.
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "bareMarker_hit" 'a REASONLESS lint-allow-pipe-grep-q marker does NOT exempt'
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "wsMarker_hit" 'a whitespace-only reason does NOT exempt'
    # The marker must be a real trailing COMMENT, not merely present somewhere on
    # the line (#928 cycle-2 review). A genuine violation whose grep SEARCH
    # STRING contains the marker text was silently exempted before this was
    # scoped — a gate bypass reachable from ordinary content.
    assert_contains "$CUR_PIPEQ_VIOLATIONS" "strBypass_hit" \
        'the marker inside a grep SEARCH STRING does NOT exempt (must be a comment)'
    assert_not_contains "$CUR_PIPEQ_VIOLATIONS" "commentpipeq_ok" 'a prose comment naming the shape is NOT flagged'
}

# MARKDOWN-EMBEDDED BASH: a scoped regression gate (#928 cycle-2 review).
#
# `list_shell_scripts` globs `*.sh`, so check 5 never walks `plugins/**/*.md` —
# yet five real `| grep -q` sites lived in EXECUTED bash embedded in two docs:
# `provision-protocol.md` writes `agent-entrypoint.sh` to disk and runs it under
# `set -uo pipefail`, and `execute-protocol.md` carries agent-run recipes, one
# gating a `--delete-branch` decision. The original sweep missed them precisely
# because it encoded a guess about FILE TYPE — the same shape as the bug it was
# fixing: a check that reads clean because it looked at the wrong corpus.
#
# WHY A SCOPED SCAN RATHER THAN A FULL MARKDOWN CORPUS. Teaching the gate to
# extract fenced bash from all 34 markdown files carrying bash blocks is a real
# change with its own false-positive surface — prose examples and
# deliberately-wrong snippets that SHOULD show the broken form. That belongs in
# its own issue. This scans only the two files whose sites were actually fixed:
# enough to stop a regression there without inventing a policy for markdown at
# large. If the broader gate lands later, delete this. merge-step.md joined
# when #1277 moved the `--delete-branch` recipe there out of execute-protocol.md
# — the site moved, so the scan follows it.
MD_EMBEDDED_FILES="
plugins/workflow/skills/provision-agent/provision-protocol.md
plugins/workflow/skills/ship-issue/execute-protocol.md
plugins/workflow/skills/ship-issue/merge-step.md
"

test_markdown_embedded_bash_has_no_pipe_grep_q() {
    local rel found=0 md_violations=""
    for rel in $MD_EMBEDDED_FILES; do
        [ -n "$rel" ] || continue
        if [ ! -f "$REPO_ROOT/$rel" ]; then
            # Fail loud rather than skip: a renamed file must not silently
            # empty this gate (the #538/#571 shape).
            md_violations="${md_violations}MISSING: $rel"$'\n'
            continue
        fi
        found=$((found + 1))
        scan_file_pipe_grep_q "$REPO_ROOT/$rel"
        if [ -n "$CUR_PIPEQ_VIOLATIONS" ]; then
            md_violations="${md_violations}${rel}: ${CUR_PIPEQ_VIOLATIONS}"
        fi
    done
    assert_true "[ $found -eq 3 ]" \
        "all three markdown files carrying embedded bash are present (gate is not vacuous)"
    assert_equals "" "$md_violations" \
        "bash embedded in provision-protocol.md / execute-protocol.md must not pipe into a quiet grep either (#928)"
}
