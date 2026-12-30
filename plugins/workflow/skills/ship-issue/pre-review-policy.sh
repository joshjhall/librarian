#!/usr/bin/env bash
# ship-issue — the pre-review pre-scan's project policy, extracted from
# pre-review-gates.sh as a sourced fragment (#1388).
#
# Sourced, not executed: it reads SCRIPT_DIR from pre-review-gates.sh, which exits 1
# if this file is missing. It answers four questions about one file: does it need no
# test, is it a test, does a declared template find its test, and is what it prints
# its output.
#
# shellcheck shell=bash

# =============================================================================
# Test-skip policy: gitignore-style patterns for files that don't need tests.
# Uses git check-ignore as the matching engine for full gitignore semantics
# (globs, ** recursion, ! negation, order-of-application).
#
# Defaults: test-skip-patterns.default (colocated with this script)
# Project settings: the [pre_review] table of librarian.toml, or the deprecated
# .claude/pre-review.yml. For each key librarian.toml wins, and the YAML file supplies
# the keys that it does not set (#1388).
# =============================================================================

_SKIP_POLICY_REPO=""
_SKIP_POLICY_LOADED=false
_PROJECT_ROOT=""
_IN_CHECKOUT=false
# Declared conventions from the project's settings (#568). Both are newline-
# delimited and EMPTY unless the project declares them, which is what keeps the
# built-in heuristics the only behaviour for a repo with no config.
#   _TEST_PATTERNS   — gitignore-style globs of files that ARE tests
#   _TEST_DISCOVERY  — {name}-templated paths locating the test FOR a source
#   _STDOUT_PATTERNS — globs of files whose stdout writes ARE the program's
#                      output, not debug leftovers (#680)
_TEST_PATTERNS=""
_TEST_DISCOVERY=""
_STDOUT_PATTERNS=""
# Extra temp repos, created only when their key is declared. Each key gets its
# OWN repo so the pattern sets cannot contaminate each other — a `scripts/*.py`
# declared as CLI output must not also mark those files as tests. MUST be
# initialized here: the script runs under `set -u`, so a bare reference before
# assignment would abort the whole scan.
_TEST_PATTERN_REPO=""
_STDOUT_PATTERN_REPO=""

# read_yaml_list KEY FILE — the list items under top-level KEY, one per line.
# Extracts the lines between `KEY:` and the next top-level key (or EOF), then
# strips the YAML list prefix and surrounding quotes. Shared by all three keys
# so they cannot drift in how they parse (#568).
#
# PURE BASH, no sed — deliberately (#679). The previous implementation opened
# with a multi-command sed brace block (`{cmd;cmd;p}`), which is GNU-only: BSD
# sed (the macOS default) rejects `;` as a command separator inside braces and
# exits 1. Because the call carried `2>/dev/null`, that error was invisible:
# every key parsed to EMPTY, the declared-convention path went inert, and the
# scan still exited 0 — a project's .claude/pre-review.yml looked applied and
# was not. The trailing quote strip compounded it with `\s`, a GNU regex
# extension that BSD sed reads as a literal `s`.
#
# The format here is a flat list of scalars, so it needs no regex engine at all.
# Parsing it in bash removes the dialect question entirely rather than trading
# one sed dialect for another, and leaves no subprocess whose failure could be
# swallowed. No `2>/dev/null`: an unreadable file is caught by the `[ -f ]`
# guard, and there is nothing else here that can write to stderr.
# >>> shared:yaml-list-parser (kept in sync with check-code-health/patterns.sh by tests/validate-shared-scanner-sync.sh)
read_yaml_list() {
    local key="$1" file="$2"
    local line item in_section=false

    [ -f "$file" ] || return 0

    # `|| [ -n "$line" ]` so a final line with no trailing newline is not lost.
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "${key}:"*)
                in_section=true
                continue
                ;;
            # Any other line starting in column 0 with a letter/underscore is
            # the NEXT top-level key, which ends this section. Matches the old
            # sed range terminator `/^[a-zA-Z_]/` exactly.
            [a-zA-Z_]*)
                in_section=false
                continue
                ;;
        esac

        $in_section || continue

        item="$line"
        # Strip the `- ` list marker: leading whitespace, the `-`, and the
        # whitespace after it. Mirrors 's/^[[:space:]]*-[[:space:]]*//' — note
        # that expression requires the `-`, so a line WITHOUT one keeps its
        # leading whitespace verbatim. Only strip when the marker is actually
        # present, or a malformed no-dash line would silently change shape.
        local unindented="${item#"${item%%[![:space:]]*}"}"
        case "$unindented" in
            -*)
                item="${unindented#-}"
                item="${item#"${item%%[![:space:]]*}"}"
                ;;
        esac

        # Strip ONE layer of surrounding quotes, leading side independent of
        # trailing — matching the old two-expression pipeline
        # (`s/^["']//` then `s/["']\s*$//`).
        case "$item" in
            \"*) item="${item#\"}" ;;
            \'*) item="${item#\'}" ;;
        esac

        # Trailing side: strip whitespace UNCONDITIONALLY, then a closing quote.
        # So `- a.py  ` and `- "a.py"  ` both land on `a.py`.
        #
        # Whitespace INSIDE the quotes is preserved (`- "a.py  "` keeps its two
        # spaces), mirroring the leading side, which likewise strips only up to
        # the opening quote. An explicit quote is the one way to declare that
        # the space is meant, so it stays the escape hatch rather than being
        # stripped along with the accidental kind.
        #
        # This deliberately DIVERGES from the old GNU pipeline (#684). That
        # expression was `["']\s*$` — the whitespace run only came off when a
        # QUOTE sat in front of it, so an unquoted `- a.py  ` kept its trailing
        # spaces. #679 mirrored the quirk byte-for-byte because its contract was
        # identical GNU output and a silent behaviour change riding along on a
        # portability fix is hard to attribute later. This is that quirk's own
        # issue, so the change is made here on purpose and in isolation.
        #
        # It is load-bearing for exactly ONE consumer, which is why it is worth
        # changing rather than pinning. A key whose values become gitignore
        # patterns is unaffected — git strips trailing whitespace from those
        # itself, so the quirk is invisible there. But a key whose values are
        # resolved as literal paths (`[ -f "$resolved" ]`) is not: a trailing
        # space names a file that does not exist, so the entry silently resolved
        # to nothing and the finding it should have suppressed was reported
        # anyway — a false finding with no visible cause. In this file that
        # consumer is `test_discovery` (see declared_test_paths).
        item="${item%"${item##*[![:space:]]}"}"
        case "$item" in
            *\") item="${item%\"}" ;;
            *\') item="${item%\'}" ;;
        esac

        # Drop blank lines, mirroring the old `sed '/^$/d'`.
        [ -n "$item" ] || continue

        command printf '%s\n' "$item"
    done <"$file"
}
# <<< shared:yaml-list-parser

# filter_test_discovery LIST — the `test_discovery` entries that are actually
# templates, dropping any that carry no `{name}` placeholder (#601).
#
# An entry without `{name}` is not a template, it is a CONSTANT: it resolves to
# the same path for every source file, so if that path exists, has_declared_test()
# is true for everything and scan_missing_tests returns early for the WHOLE run —
# a silent false negative that takes the category to zero rows while the scan
# still exits 0 and still prints its other categories.
#
# The shape that triggers it is the natural way to reach for this key ("map this
# one oddly-named test to its source"), which is why it is rejected loudly here
# rather than documented as a caveat. A genuine per-source mapping needs its own
# config key with an explicit source side; this key is templates only.
#
# Warns on stderr, never stdout — stdout carries the TSV contract that the review
# harness parses (file/line/category/evidence/certainty), so a diagnostic there
# would be read as a finding.
filter_test_discovery() {
    local list="$1" entry kept="" dropped=""

    [ -n "$list" ] || return 0

    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        case "$entry" in
            *'{name}'*) kept="${kept:+${kept}
}${entry}" ;;
            # Comma-joined, not space-joined: a template path may legitimately
            # contain a space, and a space-joined list would leave the warning
            # ambiguous about where one rejected entry ends and the next begins.
            *) dropped="${dropped:+${dropped}, }${entry}" ;;
        esac
    done <<EOF
$list
EOF

    if [ -n "$dropped" ]; then
        command printf '%s\n' \
            "Warning: ignoring test_discovery entries with no {name} placeholder: ${dropped}" \
            "  A constant path resolves for EVERY source, which would silence missing-test-file for the entire run." \
            "  Use a template (e.g. tests/validate-{name}.sh); a per-source mapping needs an explicit source side." >&2
    fi

    [ -n "$kept" ] && command printf '%s\n' "$kept"
    return 0
}

# policy_list KEY — sets POLICY_LIST to the project's items for KEY, one per line.
# Returns 1 when librarian.toml cannot be used, after saying why on stderr: the project
# may have set the key there, so the YAML file's answer could be the wrong one.
policy_list() {
    local rc=0 toml="$_PROJECT_ROOT/librarian.toml" hidden="$_PROJECT_ROOT/.librarian.toml"
    # The loader finds a repo without git, so it could read a file that git finds no
    # checkout for, and that load_test_skip_policy said is not read.
    if [ "$_IN_CHECKOUT" = true ] && { [ -e "$toml" ] || [ -L "$toml" ] || [ -e "$hidden" ] || [ -L "$hidden" ]; }; then
        POLICY_LIST="$(CDPATH='' cd -- "$_PROJECT_ROOT" &&
            "${BASH:-bash}" "$SCRIPT_DIR/../../scripts/librarian-config.sh" get "pre_review.$1")" || rc=$?
        # Exit 3 is an unset key. An empty list is set, and turns the YAML's off.
        [ "$rc" -ne 0 ] || return 0
        [ "$rc" -eq 3 ] || return 1
    fi
    POLICY_LIST="$(read_yaml_list "$1" "$_PROJECT_ROOT/.claude/pre-review.yml")"
}

# new_pattern_repo — sets PATTERN_REPO to an empty git repo for a pattern list.
# Returns 1, after saying why, when it cannot make one.
new_pattern_repo() {
    PATTERN_REPO=$(command mktemp -d) || return 1
    command git init -q "$PATTERN_REPO" && command mkdir -p "$PATTERN_REPO/.git/info" && return 0
    command rm -rf "$PATTERN_REPO"
    return 1
}

# load_test_skip_policy — Merge default + project patterns into a temp git repo.
# pre-review-gates.sh calls it once, before the scan: a first call from a subshell would
# lose both the result and the failure. Returns 1 when the settings cannot be used.
# The caller tests the result, which turns errexit off in here: check every step, or a
# failed one leaves the scan with other patterns than the project's.
load_test_skip_policy() {
    $_SKIP_POLICY_LOADED && return

    new_pattern_repo || return 1
    _SKIP_POLICY_REPO="$PATTERN_REPO"

    local merged="${_SKIP_POLICY_REPO}/merged-patterns"
    : >"$merged" || return 1

    # 1. Load defaults (colocated with this script)
    local defaults="${SCRIPT_DIR}/test-skip-patterns.default"
    if [ -f "$defaults" ]; then
        command cat "$defaults" >>"$merged" || return 1
        command printf '\n' >>"$merged" || return 1
    fi

    # 2. Load the project's settings
    _IN_CHECKOUT=true
    _PROJECT_ROOT=$(command git rev-parse --show-toplevel 2>/dev/null) || {
        _IN_CHECKOUT=false
        _PROJECT_ROOT=$(command pwd)
        # There is no repo level outside a repo, which would be silent.
        local file
        for file in "$_PROJECT_ROOT/librarian.toml" "$_PROJECT_ROOT/.librarian.toml"; do
            [ -e "$file" ] || [ -L "$file" ] || continue
            echo "pre-review-gates.sh: git finds no checkout here, so librarian.toml is not read" >&2
            break
        done
    }
    if [ -f "$_PROJECT_ROOT/.claude/pre-review.yml" ]; then
        echo "pre-review-gates.sh: .claude/pre-review.yml is deprecated; move its settings to the [pre_review] table of librarian.toml" >&2
    fi

    policy_list test_skip_patterns || return 1
    command printf '%s\n' "$POLICY_LIST" >>"$merged" || return 1

    # Declared test conventions (#568). A repo whose tests the built-in
    # heuristics cannot infer declares them here rather than hoping a
    # widened heuristic guesses right — a wrongly-inferred test is a SILENT
    # false negative, so the built-ins stay conservative and this is the
    # supported escape hatch.
    policy_list test_patterns || return 1
    _TEST_PATTERNS="$POLICY_LIST"
    policy_list test_discovery || return 1
    _TEST_DISCOVERY="$(filter_test_discovery "$POLICY_LIST")"

    # Files whose stdout writes ARE the program's output (#680). Same
    # parser, same matching engine — the keys cannot drift in how
    # they are read or matched, which is the point of routing them all
    # through policy_list + check-ignore.
    policy_list stdout_is_output || return 1
    _STDOUT_PATTERNS="$POLICY_LIST"

    # test_patterns are matched by the same git check-ignore engine as the
    # skip patterns, in their OWN exclude file so the two sets cannot
    # contaminate each other.
    if [ -n "$_TEST_PATTERNS" ]; then
        new_pattern_repo || return 1
        _TEST_PATTERN_REPO="$PATTERN_REPO"
        command printf '%s\n' "$_TEST_PATTERNS" \
            >"${_TEST_PATTERN_REPO}/.git/info/exclude" || return 1
    fi

    # ...and a THIRD repo for stdout_is_output, for the same reason: sharing
    # a repo with test_patterns would silently make every declared-CLI file
    # a declared TEST, suppressing missing-test-file and untested-public-api
    # as a side effect — the exact conflation #680 rejected when it declined
    # to reuse test_skip_patterns.
    if [ -n "$_STDOUT_PATTERNS" ]; then
        new_pattern_repo || return 1
        _STDOUT_PATTERN_REPO="$PATTERN_REPO"
        command printf '%s\n' "$_STDOUT_PATTERNS" \
            >"${_STDOUT_PATTERN_REPO}/.git/info/exclude" || return 1
    fi

    # Symlink as .git/info/exclude so git check-ignore uses our patterns
    command ln -sf "$merged" "${_SKIP_POLICY_REPO}/.git/info/exclude" || return 1

    _SKIP_POLICY_LOADED=true
}

# matches_declared_test_pattern FILE — 0 when the project declared this file as
# a test via `test_patterns` (#568). Always false when nothing was declared.
matches_declared_test_pattern() {
    load_test_skip_policy
    [ -n "$_TEST_PATTERN_REPO" ] || return 1

    local relpath="$1"
    if [ -n "$_PROJECT_ROOT" ] && [ "$_PROJECT_ROOT" != "." ]; then
        relpath="${relpath#"${_PROJECT_ROOT}/"}"
    fi
    case "$relpath" in
        /*) relpath="${relpath#/}" ;;
    esac
    command git -C "$_TEST_PATTERN_REPO" check-ignore -q --no-index "$relpath" 2>/dev/null
}

# matches_declared_stdout_pattern FILE — 0 when the project declared this file
# under `stdout_is_output` (#680): its print/console.log IS the program's
# output, not a debug leftover. Always false when nothing was declared, so a
# repo with no config keeps today's behaviour exactly.
#
# Scoped to the PRINT family by its only caller (scan_debug_statements) —
# breakpoints keep firing in a declared file. Deliberately a separate key from
# `test_skip_patterns`: "needs no test of its own" and "legitimately writes to
# stdout" are different claims, and reusing the former would silence
# missing-test-file as a side effect.
matches_declared_stdout_pattern() {
    load_test_skip_policy
    [ -n "$_STDOUT_PATTERN_REPO" ] || return 1

    local relpath="$1"
    if [ -n "$_PROJECT_ROOT" ] && [ "$_PROJECT_ROOT" != "." ]; then
        relpath="${relpath#"${_PROJECT_ROOT}/"}"
    fi
    case "$relpath" in
        /*) relpath="${relpath#/}" ;;
    esac
    command git -C "$_STDOUT_PATTERN_REPO" check-ignore -q --no-index "$relpath" 2>/dev/null
}

# declared_test_paths FILE — existing files that the project's `test_discovery`
# templates resolve to for this source, one per line (#568). Each template
# carries `{name}`, the source basename with its extension stripped; templates
# are repo-relative unless absolute. Empty when nothing is declared or nothing
# resolves.
#
# TRUST MODEL: templates are NOT sanitized, and a relative template is joined to
# _PROJECT_ROOT without normalizing `..`, so `../../../etc/{name}` resolves
# outside the repo and can suppress a finding. That is accepted, not overlooked:
# the settings file is the audited repo's OWN file, and the pre-existing
# `test_skip_patterns` key already suppresses any finding with a single line
# (`src/**`), so this grants no capability a hostile config did not already
# have. It is a footgun to document, not a privilege boundary to enforce —
# a template that points outside the repo is a config bug worth noticing.
# The `{name}` expansion itself is a pure bash substitution (no eval, no sed),
# so a source name carrying shell or regex metacharacters cannot alter the
# template or escape the `[ -f ]` test.
#
# That reasoning covers a HOSTILE config. It does not cover an HONEST one that
# quietly disables a detector, which is the failure #601 found: an entry with no
# `{name}` is a constant, resolves for every source, and silences
# missing-test-file for the whole run. Those entries are rejected up front by
# filter_test_discovery(), so every template reaching this function carries a
# placeholder — the loop below can assume expansion actually varies per source.
declared_test_paths() {
    load_test_skip_policy
    [ -n "$_TEST_DISCOVERY" ] || return 0

    local base name_no_ext template resolved
    base="${1##*/}"
    name_no_ext="${base%.*}"

    while IFS= read -r template; do
        [ -n "$template" ] || continue
        # Pure bash substitution — no sed, so a name containing regex or sed
        # metacharacters cannot alter the template.
        resolved="${template//\{name\}/$name_no_ext}"
        case "$resolved" in
            /*) ;;
            *) resolved="${_PROJECT_ROOT}/${resolved}" ;;
        esac
        [ -f "$resolved" ] && command printf '%s\n' "$resolved"
    done <<EOF
$_TEST_DISCOVERY
EOF
}

# has_declared_test FILE — 0 when at least one declared template resolves.
has_declared_test() {
    local hit
    hit="$(declared_test_paths "$1")"
    [ -n "$hit" ]
}

# is_test_skipped FILE — returns 0 if the file matches skip patterns
is_test_skipped() {
    load_test_skip_policy

    local file="$1"
    # Convert to project-relative path so gitignore patterns like
    # "src/critical/*.css" and "!config/**/*.rb" work correctly.
    local relpath="$file"
    if [ -n "$_PROJECT_ROOT" ] && [ "$_PROJECT_ROOT" != "." ]; then
        relpath="${file#"${_PROJECT_ROOT}/"}"
    fi
    # Fallback: strip leading / for any remaining absolute paths
    case "$relpath" in
        /*) relpath="${relpath#/}" ;;
    esac
    command git -C "$_SKIP_POLICY_REPO" check-ignore -q --no-index "$relpath" 2>/dev/null
}

# Cleanup temp repos on exit.
#
# ONE BRANCH PER mktemp -d ABOVE. Adding a declared-convention key means adding
# a repo in load_test_skip_policy AND a branch here — the two go together, and
# the omission is silent: the scan still exits 0 and only leaks a directory per
# run. Keep this list in step with the `_*_REPO` declarations at the top of the
# file.
cleanup_skip_policy() {
    if [ -n "$_SKIP_POLICY_REPO" ]; then
        command rm -rf "$_SKIP_POLICY_REPO"
    fi
    if [ -n "$_TEST_PATTERN_REPO" ]; then
        command rm -rf "$_TEST_PATTERN_REPO"
    fi
    if [ -n "$_STDOUT_PATTERN_REPO" ]; then
        command rm -rf "$_STDOUT_PATTERN_REPO"
    fi
}
trap cleanup_skip_policy EXIT
