#!/usr/bin/env bash
# Tree-walking invariants split out of validate-golem-scripts.sh (#1330).
#
# Each test here scans a whole directory under plugins/ rather than exercising
# one golem script, so it covers files it never names. tests/lib/narrow.sh
# classifies a gate whose text walks the tree as ALWAYS-RUN — and while these
# lived inside the golem-scripts fragments, that one `find` made the whole
# 31-fragment suite (the repo's slowest stage) run on every narrowed push, even
# a one-line skill edit. Here they keep that always-run guarantee at a cost of a
# couple of seconds, and the golem suite is free to narrow per fragment.
#
# Add a check here, not to a tests/golem-scripts/ fragment, when it greps or
# finds across plugins/ rather than driving a script — a fragment is selected by
# the scripts it names, so a tree scan there would silently stop running on a
# push that touches only the file it exists to catch.
#
# Pure bash + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG="$REPO_ROOT/plugins/workflow/scripts/config.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "golem tree-walking invariants (#1330)"

# --- GIT_ENV_SCRUB_VARS is listed nowhere but config.sh (#356) ---------------

# The tree half of 30-config-repo-root.sh's single-source test (which keeps the
# config.sh half: the exact list, the clobber, the in-file count of 1).
test_git_env_scrub_literal_only_in_config() {
    # Fingerprint on the trailing member: a re-listed copy elsewhere would name
    # it too. `grep -rl` prints one path per file; expect exactly config.sh.
    local hits
    hits="$(command grep -rlF 'GIT_ALTERNATE_OBJECT_DIRECTORIES' \
        "$REPO_ROOT/plugins" 2>/dev/null | command sort)"
    assert_equals "$CONFIG" "$hits" \
        "GIT_ALTERNATE_OBJECT_DIRECTORIES appears under plugins/ only in config.sh (#356)"
}

# --- golem-work.sh: no workflow doc shows a worktree-refused spelling (#1209) --

# The bug was a DOC bug as much as a CLI one: the script worked, the documented
# spelling was refused. So pin the docs. Corpus = every workflow skill plus the
# workflow README; dev-core's loop contracts use `complete` as a STATUS value and
# are rightly out (unbackticked, as orchestrate's prose uses it, never matches).
# Three shapes, all live before #1209: the full command
# (`golem-work.sh complete {id}`), the bare backticked verb beside a `register`
# (`register workflow`/`complete`), and a backticked verb WITH its argument in a
# span of its own (`...register bash ...` then `complete {id}`) — the last two
# a golem-work-anchored grep missed. The one sentence that names the old verb to
# explain the rename (two lines of background-work.md) is exempted by its exact
# phrasing in that file only, and the exemption is counted: a third exempted
# line — say a runnable recipe that merely mentions `builtin` — fails rather
# than hides.
test_work_docs_never_show_refused_verb() {
    local root="$REPO_ROOT/plugins/workflow" corpus raw hits exempt n
    local md_re='golem-work\.sh[^`]*[[:space:]]complete([[:space:]]|$)|`complete([[:space:]][^`]*)?`'
    # shellcheck disable=SC2016  # literal fixture line, never expanded
    n="$(printf '%s\n' '`golem-work.sh register bash "x" --pid {pid}` then `complete {id}`' |
        command grep -cE "$md_re" || true)"
    assert_equals "1" "$n" "markdown regex fires on a backticked verb carrying its argument"
    corpus="$(command find "$root/skills" "$root/README.md" -name '*.md' -type f)"
    n="$(printf '%s\n' "$corpus" | command grep -c .)"
    assert_true "[ \"$n\" -ge 10 ]" "the doc corpus is non-empty (found $n files)"
    # shellcheck disable=SC2086  # word-split the newline-separated file list
    raw="$(command grep -nE "$md_re" $corpus || true)"
    # #1247 adds the refusal MATRIX's own row + its explanation: a measurement
    # of the refused spelling, not a recipe. Exact-phrase and counted, as above.
    exempt='/golem/background-work\.md:[0-9]+:(Spell it `finish`, never `complete` \(#1209\)|bash.s string-evaluating `complete` builtin)'
    exempt="$exempt"'|/next-issue/worktree-safe-recipes\.md:[0-9]+:(\| `golem-work\.sh complete work-0-none` \| \*\*refused\*\* \||`complete` is bash.s builtin \(\*"runs a string through complete"\*\))'
    hits="$(printf '%s\n' "$raw" | command grep -vE "$exempt" | command grep . || true)"
    assert_equals "" "$hits" "no workflow doc shows the refused \`complete\` verb"
    n="$(printf '%s\n' "$raw" | command grep -cE "$exempt" || true)"
    assert_equals "4" "$n" "exactly the #1209 rename sentence + the #1247 matrix row and gloss are exempted"
    # The COMMAND form is wrong in any workflow file of any type — a schema
    # description or a script comment instructs a golem just as a skill does (the
    # orchestrate schema still named it after the markdown sweep). Only the
    # script that defines the alias may spell it, to explain the rename. Two
    # regexes, split by file type: in a script or doc the gap may cross quotes —
    # a quoted "${CLAUDE_PLUGIN_ROOT}/scripts/golem-work.sh" path, or a quoted
    # option before the verb — and stops only at a backtick span; in JSON it
    # must also stop at `"`, or one string's verb would match the next string.
    local text_re='golem-work\.sh[^`]*[[:space:]]complete([[:space:]`"]|$)' line
    local json_re='golem-work\.sh"?[^`"]*[[:space:]]complete([[:space:]`"]|$)'
    # shellcheck disable=SC2016  # literal fixture lines, never expanded
    for line in \
        'golem-work.sh complete {id}' \
        '"${CLAUDE_PLUGIN_ROOT}/scripts/golem-work.sh" complete "$id"' \
        'golem-work.sh --golem "$g" complete "$id"' \
        '<skill-base-dir>/../../scripts/golem-work.sh complete'; do
        n="$(printf '%s\n' "$line" | command grep -cE "$text_re" || true)"
        assert_equals "1" "$n" "command-form regex fires on: $line"
    done
    # shellcheck disable=SC2016  # literal fixture lines, never expanded
    for line in \
        'golem-work.sh finish {id}' \
        '`golem-work.sh register bash "x" --pid {pid}` then `finish {id}`'; do
        n="$(printf '%s\n' "$line" | command grep -cE "$text_re" || true)"
        assert_equals "0" "$n" "command-form regex stays quiet on: $line"
    done
    # shellcheck disable=SC2016  # literal fixture line, never expanded
    n="$(printf '%s\n' '"`golem-work.sh finish` (which writes this `complete` event)"' |
        command grep -cE "$json_re" || true)"
    assert_equals "0" "$n" "JSON command-form regex stays quiet on the schema's event note"
    # shellcheck disable=SC2016  # literal fixture line, never expanded
    n="$(printf '%s\n' '"description": "`golem-work.sh complete` is idempotent"' |
        command grep -cE "$json_re" || true)"
    assert_equals "1" "$n" "JSON command-form regex fires on the pre-#1209 schema shape"
    # Vacuity control, structural rather than content-anchored: the walk must
    # reach the files that name the script at all (13 at #1209), so a wrong
    # \$root cannot read as a clean tree — and no single comment's wording holds
    # the test up.
    n="$(command grep -rlE 'golem-work\.sh' "$root" | command grep -c . || true)"
    assert_true "[ \"$n\" -ge 10 ]" "the command-form scan reaches the files naming golem-work.sh (found $n)"
    raw="$(command grep -rnE "$text_re" "$root" --exclude='*.json' || true)
$(command grep -rnE "$json_re" "$root" --include='*.json' || true)"
    # The exemption is the rename note's COMMENT lines in golem-work.sh, counted —
    # not the whole file, whose usage heredoc is exactly what a golem reads.
    # Plus the #1247 refusal-matrix row, which records the refused form as measured.
    local note_re='/scripts/golem-work\.sh:[0-9]+:#|/next-issue/worktree-safe-recipes\.md:[0-9]+:\| `golem-work\.sh complete work-0-none` \| \*\*refused\*\* \|'
    hits="$(printf '%s\n' "$raw" | command grep -vE "$note_re" | command grep . || true)"
    assert_equals "" "$hits" "no workflow file of any type spells the refused command form"
    n="$(printf '%s\n' "$raw" | command grep -cE "$note_re" || true)"
    assert_equals "2" "$n" "exactly the golem-work.sh rename note + the #1247 matrix row are exempted"
}

# Same class as #1209 with a different trigger: an argument VALUE, not the verb
# (#1241). A worktree-isolated session refuses any command whose text contains a
# git operation it cannot verify stays in-tree, quoted description included, so
# `register bash "git push"` never runs in a golem. Corpus = every file under
# plugins/workflow of any type, as for the command form above. The word boundary
# before `git` is spelled as a class, not `\b`, to stay BSD-clean; each quote
# style bounds its own description, so an apostrophe inside "..." still matches.
# Keyed on SHAPE, not on argument order: `register`, then a kind from its closed
# set (`bash|monitor|workflow`), then the first quoted argument, with
# no quote in between. `register` takes its flags anywhere, so this covers every
# flag placement at once — patching one order at a time missed a new placement
# each review cycle. Optional `\` before a quote covers a JSON-escaped string.
# Line-oriented: a description wrapped onto the line after `register <kind>` is
# out of scope (no doc wraps one today). It keys on `git <word-or-flag>`, not a
# bare `git`: measured live, isolation accepted `register bash "push via git"`.
test_work_docs_never_show_git_in_description() {
    local root="$REPO_ROOT/plugins/workflow" re raw n line
    local git='git[[:space:]]+[a-z-]' edge='[^[:alnum:]_-]' q='\\?'
    local call="register[[:space:]]+[^\"']*(bash|monitor|workflow)[^\"']*"
    re="${call}(${q}\"([^\"]*$edge)?$git|${q}'([^']*$edge)?$git)"
    # shellcheck disable=SC2016  # literal fixture lines, never expanded
    for line in \
        '<skill-base-dir>/../../scripts/golem-work.sh register bash "git push" --pid {pid}' \
        '`golem-work.sh register monitor "wait on git fetch"` then `finish {id}`' \
        "golem-work.sh register bash 'git push -u origin HEAD'" \
        "golem-work.sh register bash \"golem's git push\"" \
        'golem-work.sh register bash "Git Push"' \
        'golem-work.sh register bash "git -C repo push" --pid {pid}' \
        'golem-work.sh register bash "git --no-pager log"' \
        'golem-work.sh register --pid {pid} bash "git push"' \
        'golem-work.sh register --golem golem-7 --pid 42 monitor "git fetch"' \
        'golem-work.sh register bash --pid {pid} "git push"' \
        '"description": "run `golem-work.sh register bash \"git push\"` first"'; do
        n="$(printf '%s\n' "$line" | command grep -ciE "$re" || true)"
        assert_equals "1" "$n" "git-in-description regex fires on: $line"
    done
    # shellcheck disable=SC2016  # literal fixture lines, never expanded
    for line in \
        'golem-work.sh register bash "pre-push suite" --pid {pid}' \
        'golem-work.sh register workflow "review harness"' \
        'golem-work.sh register bash "Digit sum"' \
        'golem-work.sh register bash "push via git" --pid {pid}' \
        'golem-work.sh register --pid {pid} bash "pre-push suite"' \
        'golem-work.sh register bash --pid {pid} "pre-push suite"' \
        '"description": "run `golem-work.sh register bash \"pre-push suite\"` first"' \
        '# get an exemption for having just seen git register the path. "git had it a' \
        "golem-work.sh register bash \"golem's suite\" --pid {pid}" \
        'golem-work.sh register bash "run-all.sh" --pid 12345'; do
        n="$(printf '%s\n' "$line" | command grep -ciE "$re" || true)"
        assert_equals "0" "$n" "git-in-description regex stays quiet on: $line"
    done
    # Vacuity control: the walk must reach register calls that HAVE a quoted
    # description, or a wrong $root reads as a clean tree. Floor = the count at
    # #1241; a doc dropping an example lowers it deliberately, in the same diff.
    n="$(command grep -rhE "${call}${q}[\"']" "$root" | command grep -c . || true)"
    assert_true "[ \"$n\" -ge 5 ]" "the scan reaches documented register descriptions (found $n)"
    raw="$(command grep -rniE "$re" "$root" || true)"
    # The one exemption: the #1247 refusal matrix records this shape AS refused —
    # a measurement row, not a recipe. Exact-line and counted, so a second
    # mention anywhere (that file included) still fails.
    local exempt='/next-issue/worktree-safe-recipes\.md:[0-9]+:\| `golem-work\.sh register bash "git push \(pre-push suite\)"` \| \*\*refused\*\* \|'
    n="$(printf '%s\n' "$raw" | command grep -cE "$exempt" || true)"
    assert_equals "1" "$n" "exactly the #1247 matrix row is exempted"
    raw="$(printf '%s\n' "$raw" | command grep -vE "$exempt" | command grep . || true)"
    assert_equals "" "$raw" "no workflow file shows a register description containing a git command"
}

# --- No hand-built status-dir join anywhere in plugins/ (#1188) ----------------

# _status_dir_hand_joins <dir> — print every `<path>:<line>:` in <dir>'s *.sh /
# *.md / *.js / *.mjs that appends GOLEM_STATUS_DIR after a `/` (`$root/$GOLEM_STATUS_DIR`,
# `/${GOLEM_STATUS_DIR}`) without a `lint-allow-status-dir-join:` marker. Such a
# spelling names `<root>//abs` when the status dir is ABSOLUTE — a path that
# exists nowhere, read as an empty registry/feed (#949). The scanner is a
# function so the vacuity fixture below runs the SAME code as the real scan.
#
# SCOPE: it matches the slash-prefixed spelling only. An aliased join
# (`sd=$GOLEM_STATUS_DIR; "$root/$sd"`) or a split literal evades it. Measured
# when written: every non-slash GOLEM_STATUS_DIR use in plugins/ sits inside the
# join itself or golem-notify's twin, so the narrow pattern loses no real site —
# a broader one would have to tell those two apart from a new alias.
_status_dir_hand_joins() {
    command grep -rnE --include='*.sh' --include='*.md' --include='*.js' --include='*.mjs' \
        '/\$\{?GOLEM_STATUS_DIR' "$1" 2>/dev/null |
        command grep -v 'lint-allow-status-dir-join:' || true
}

# Every status-dir consumer goes through config.sh's golem_join_status_dir; the
# only spellings left are the join itself and golem-notify.sh's documented inline
# twin, each carrying the marker. Three guards keep this from passing vacuously:
# the corpus must be non-empty, the marked LINES must be exactly those two —
# one per file, so a second marked hand-join inside either file fails too, not
# just a marker in a third file — and the scanner must fire on a planted
# violation and stay silent on a marked one.
test_no_hand_built_status_dir_join() {
    local plugins="$REPO_ROOT/plugins" hits n marked tmp
    n="$(command find "$plugins" -name '*.sh' -type f | command wc -l)"
    n="${n//[[:space:]]/}"
    assert_true "[ '$n' -gt 50 ]" "the scan covers plugins/'s shell corpus (found $n files)"

    hits="$(_status_dir_hand_joins "$plugins")"
    assert_output_empty "$hits" \
        "no hand-built \$root/\$GOLEM_STATUS_DIR join in plugins/ — use golem_join_status_dir (#1188)"

    # One `<path>` per marked LINE (grep -n, then the line number stripped), so a
    # file appears once per marker it carries.
    marked="$(command grep -rnE --include='*.sh' --include='*.md' --include='*.js' --include='*.mjs' \
        'lint-allow-status-dir-join:' "$plugins" 2>/dev/null |
        command sed -e "s|^$plugins/||" -e 's|:[0-9][0-9]*:.*||' |
        LC_ALL=C command sort | command tr '\n' ' ' || true)"
    assert_equals "workflow/hooks/golem-notify.sh workflow/scripts/config.sh " "$marked" \
        "exactly one marked line each in the join itself and golem-notify's inline twin, nowhere else"

    tmp="$(command mktemp -d)"
    command printf '%s\n' 'd="$root/$GOLEM_STATUS_DIR"' >"$tmp/bad.sh"
    command printf '%s\n' 'd="$root/${GOLEM_STATUS_DIR}/x"' >"$tmp/braced.md"
    command printf '%s\n' 'd="$root/$GOLEM_STATUS_DIR" # lint-allow-status-dir-join: fixture' >"$tmp/ok.sh"
    command printf '%s\n' 'const d = `${root}/${GOLEM_STATUS_DIR}`' >"$tmp/harness.mjs"
    hits="$(_status_dir_hand_joins "$tmp")"
    command rm -rf "$tmp"
    assert_contains "$hits" "bad.sh:1:" "the scanner fires on a planted \$root/\$GOLEM_STATUS_DIR"
    assert_contains "$hits" "braced.md:1:" "the scanner fires on the braced spelling in a .md recipe"
    assert_contains "$hits" "harness.mjs:1:" "the scanner covers .js/.mjs harnesses too"
    assert_not_contains "$hits" "ok.sh" "a marked line is exempt"
}

run_test test_git_env_scrub_literal_only_in_config "GIT_ALTERNATE_OBJECT_DIRECTORIES appears under plugins/ only in config.sh (#356)"
run_test test_work_docs_never_show_refused_verb "golem-work: no workflow doc shows the worktree-refused completion verb (#1209)"
run_test test_work_docs_never_show_git_in_description "golem-work: no workflow doc shows a register description naming a git command (#1241)"
run_test test_no_hand_built_status_dir_join "config.sh: no plugins/ script hand-builds \$root/\$GOLEM_STATUS_DIR; every join goes through golem_join_status_dir (#1188)"

generate_report
