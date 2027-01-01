#!/usr/bin/env bash
# Commit-scope template gate (issue #1243).
#
# No workflow skill may hand a golem a Conventional-Commit template with a
# LITERAL scope — `fix(review): …`, `fix(ci): {summary}`. The scope came from the
# skill, not from the target repo, so any repo that restricts scopes rejects the
# commit at commit-msg time. #1243 hit it live: `review` is not in this repo's
# `.conform.yaml` enum, so every golem whose review cycle produced a fix had its
# commit refused and re-scoped by hand. `fix(ci)` passed here only because `ci`
# happens to be on this repo's list; the plugin installs into repos whose lists
# differ, so no literal is right everywhere.
#
# The fix is a `{scope}` placeholder resolved by ONE rule, in
# ship-issue/execute-protocol.md § "Resolving `{scope}`". This gate is what
# stops a future edit from re-typing a literal.
#
# WHAT IT MATCHES: a Conventional-Commit type followed by a parenthesised scope
# that starts with a letter or digit (either case — `fix(Review):` is as
# hardcoded as `fix(review):`), then `:` (optionally `!:`). A `{scope}`
# placeholder starts with `{`, so it never matches; neither does a scope-less
# `fix: …`. The type list is a WHITELIST so prose like `run(s):` or
# `dimension(s):` is not mistaken for a commit header, and a bare plural suffix
# on a whitelisted word (`test(s):`, `fix(es):`) is erased before matching.
#
# WHY plugins/workflow ONLY: that plugin is what golems execute. dev-core's
# git-workflow style guide quotes `fix(auth): …` as an EXAMPLE of a well-formed
# message — a sample for a human, not a template a golem runs.
#
# EXEMPTION: a line carrying `lint-allow-literal-scope: <reason>` is skipped —
# the same marker shape as lint-shell-portability.sh's `lint-allow-*`.
#
# ROOT OVERRIDE: COMMIT_SCOPE_LINT_ROOT points the scan at a fixture tree
# (tests/validate-commit-scope-templates.sh plants fire/clean cases there).
#
# FLOOR: a scan that walked zero markdown files fails rather than passing —
# a wrong root would otherwise read as "no hardcoded scopes" (#934's vacuous-scan
# shape).
#
# bash-3.2 clean, BSD-regex clean. Exits the reserved 77 sentinel when a required
# tool is absent — never 0, which would be indistinguishable from a pass.

set -euo pipefail
# bash 3.2: without this, a failed `command x || ...` ends the script (#1950).
[ "${BASH_VERSINFO[0]}" -ge 5 ] || command() { if [[ " cd echo printf read " == *" ${1-} "* ]]; then builtin "$@"; else (builtin command "$@"); fi; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCAN_ROOT="${COMMIT_SCOPE_LINT_ROOT:-$REPO_ROOT/plugins/workflow}"

for tool in grep find; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        command printf '[SKIP] lint-commit-scope-templates: %s not found on PATH\n' "$tool" >&2
        exit 77
    fi
done

if [ ! -d "$SCAN_ROOT" ]; then
    command printf 'lint-commit-scope-templates: scan root not found: %s\n' "$SCAN_ROOT" >&2
    exit 1
fi

TYPES='feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert'
PATTERN="(^|[^[:alnum:]_])(${TYPES})\\([[:alnum:]][[:alnum:]_./-]*\\)!?:"
MARKER='lint-allow-literal-scope:'

FILES=0
HITS=""
while IFS= read -r md; do
    [ -n "$md" ] || continue
    FILES=$((FILES + 1))
    # Plural prose — `test(s):`, `fix(es):` — reads as a header to PATTERN, so
    # erase those suffixes first. Rewriting rather than skipping the line keeps a
    # real literal on the same line visible; sed preserves line numbering.
    # `|| true`: grep exits 1 on no match, which `set -e` would treat as fatal.
    matches="$({ command sed -E "s/(${TYPES})\\((e?s)\\)(!?:)/\\1\\3/g" "$md" 2>/dev/null |
        command grep -nE -- "$PATTERN" || true; })"
    [ -n "$matches" ] || continue
    while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        case "$hit" in
            *"$MARKER"*) continue ;;
        esac
        HITS="${HITS}    ${md#"$SCAN_ROOT"/}:${hit}
"
    done <<EOF
$matches
EOF
done <<EOF
$(command find "$SCAN_ROOT" -type f -name '*.md' 2>/dev/null | LC_ALL=C sort)
EOF

if [ "$FILES" -eq 0 ]; then
    command printf 'lint-commit-scope-templates: scanned 0 markdown files under %s — refusing a vacuous pass.\n' "$SCAN_ROOT" >&2
    exit 1
fi

if [ -n "$HITS" ]; then
    count="$(command printf '%s' "$HITS" | command grep -c .)"
    command printf 'HARDCODED COMMIT SCOPE in a workflow template (a scope-restricted repo rejects it, #1243):\n' >&2
    command printf '%s' "$HITS" >&2
    command printf '  Use `{type}({scope})` and resolve it per ship-issue/execute-protocol.md § "Resolving `{scope}`",\n' >&2
    command printf '  or mark a deliberate literal with `%s <reason>`.\n' "$MARKER" >&2
    command printf '\n[FAIL] lint-commit-scope-templates: %s hardcoded scope(s)\n' "$count" >&2
    exit 1
fi

command printf '[ok] commit-scope templates: %s workflow markdown files, no hardcoded scopes.\n' "$FILES"
