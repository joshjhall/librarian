#!/usr/bin/env bash
# Shared-/tmp publish-body gate (issue #1425).
#
# No plugin skill may tell an agent to publish content from a host `/tmp` path —
# `gh issue create --body-file /tmp/deferred-finding-{n}.md`. Host `/tmp` is
# shared by every golem, every PR, and every repo on the host, and nothing
# removes those files. The Write tool refuses to overwrite a file it has not
# read, so the agent's write fails, and the publish step then posts whatever
# was already there: ANOTHER golem's stale text, at exit 0. #1422 and #1423 were
# filed that way on 2026-12-17. `mktemp` does not help — an existing unread file
# fails Write identically — so the remedy is a unique path in the agent's own
# worktree (ship-issue/deferred-findings.md), and this gate stops the host-/tmp
# spelling from coming back.
#
# WHAT IT MATCHES: a publish-from-file flag — `--body-file`, `--notes-file`, or
# gh's short `-F` — followed by whitespace or `=`, an optional quote or
# backtick, and a shared host scratch path: `/tmp/`, `/var/tmp/`, `/dev/shm/`,
# or `$TMPDIR` / `${TMPDIR}`. ANY such path fires, not only a fixed name: every
# host-scratch body path is shared. A worktree-relative path such as
# `.claude/tmp/…` does not start with `/tmp/`, so it never matches.
#
# WHY plugins/ (all three plugins): any skill body is a template an agent runs.
#
# EXEMPTION: a line carrying `lint-allow-shared-tmp-body: <reason>` is skipped —
# the same marker shape as lint-shell-portability.sh's `lint-allow-*`.
#
# ROOT OVERRIDE: SHARED_TMP_BODY_LINT_ROOT points the scan at a fixture tree
# (tests/validate-shared-tmp-body.sh plants fire/clean cases there).
#
# FLOOR: a scan that walked zero markdown files fails rather than passing — a
# wrong root would otherwise read as "no shared /tmp bodies".
#
# bash-3.2 clean, BSD-regex clean. Exits the reserved 77 sentinel when a required
# tool is absent — never 0, which would be indistinguishable from a pass.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCAN_ROOT="${SHARED_TMP_BODY_LINT_ROOT:-$REPO_ROOT/plugins}"

for tool in grep find sort; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        command printf '[SKIP] lint-shared-tmp-body: %s not found on PATH\n' "$tool" >&2
        exit 77
    fi
done

if [ ! -d "$SCAN_ROOT" ]; then
    command printf 'lint-shared-tmp-body: scan root not found: %s\n' "$SCAN_ROOT" >&2
    exit 1
fi

PATTERN="(^|[^[:alnum:]_-])(--body-file|--notes-file|-F)([[:space:]]+|=)[\"'\`]?((/var)?/tmp/|/dev/shm/|\\\$\\{?TMPDIR)"
MARKER='lint-allow-shared-tmp-body:'

FILES=0
HITS=""
while IFS= read -r md; do
    [ -n "$md" ] || continue
    FILES=$((FILES + 1))
    # `|| true`: grep exits 1 on no match, which `set -e` would treat as fatal.
    matches="$(command grep -nE -- "$PATTERN" "$md" 2>/dev/null || true)"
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
    command printf 'lint-shared-tmp-body: scanned 0 markdown files under %s — refusing a vacuous pass.\n' "$SCAN_ROOT" >&2
    exit 1
fi

if [ -n "$HITS" ]; then
    count="$(command printf '%s' "$HITS" | command grep -c .)"
    command printf 'PUBLISH BODY FROM SHARED HOST /tmp (another agent'"'"'s stale file gets posted, #1425):\n' >&2
    command printf '%s' "$HITS" >&2
    command printf '  Write the body to a unique worktree path and verify it before and after publishing —\n' >&2
    command printf '  see workflow/skills/ship-issue/deferred-findings.md — or mark a deliberate case with `%s <reason>`.\n' "$MARKER" >&2
    command printf '\n[FAIL] lint-shared-tmp-body: %s shared /tmp body recipe(s)\n' "$count" >&2
    exit 1
fi

command printf '[ok] shared-/tmp publish bodies: %s plugin markdown files, none publish from host /tmp.\n' "$FILES"
