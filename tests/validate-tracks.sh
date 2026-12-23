#!/usr/bin/env bash
# tracks.sh — the only writer of the orchestrate plan, tracks.json (#1647).
#
# The rules are unit-tested in tests/python/test_tracks*.py. This suite covers
# what those cannot: the wrapper (status-dir resolution, exit codes through a
# real process, the missing-python refusal), one end-to-end run, and that no
# workflow doc tells a reader to write tracks.json any other way.
#
# The doc scan is a heuristic over markdown blocks, so its own fixtures run
# first: a scan that stopped matching would otherwise read as a clean result.
#
# bash-3.2 clean; no network (every call passes --meta or needs no metadata).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKFLOW="$REPO_ROOT/plugins/workflow"
TRACKS="$WORKFLOW/scripts/tracks.sh"

if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    echo "validate-tracks: needs python3 >= 3.11 (skipping)"
    exit 77
fi

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "tracks.sh, the only writer of tracks.json (#1647)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/validate-tracks.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# Run from DIR with no inherited golem or git state. BASH_ENV is dropped because
# a profile it names can put the real python3 back in front of a PATH stub.
in_dir() {
    local dir="$1"
    shift
    (cd "$dir" && env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uGOLEM_STATUS_DIR \
        -uGOLEM_WORKTREE_DIR -uGOLEM_BRANCH_PREFIX "$@")
}

# Sets RC and OUT (stdout and stderr together).
run_in() {
    RC=0
    OUT="$(in_dir "$@" 2>&1)" || RC=$?
}

REPO="$SANDBOX/repo"
LINKED="$SANDBOX/linked"
in_dir "$SANDBOX" git init -q "$REPO"
in_dir "$REPO" git -c user.name=t -c user.email=t@example.invalid \
    -c commit.gpgsign=false commit -q --allow-empty -m init
in_dir "$REPO" git worktree add -q "$LINKED" 2>/dev/null
STATUS="$REPO/.worktrees/.status"
PLAN="$STATUS/tracks.json"
META="$SANDBOX/meta.json"
COMPOSED="$SANDBOX/composed.json"

printf '%s\n' '{"tracks": [
  {"lane": 0, "issues": [1, 2, 3, 4, 5, 6], "dispatched": false},
  {"lane": 1, "issues": [10], "dispatched": false}]}' >"$COMPOSED"
python3 - "$META" <<'PY'
import json, sys
issues = {str(n): {"state": "open", "labels": ["effort/small"], "body": ""} for n in range(1, 12)}
issues["7"]["body"] = "Follow-up of #2"
with open(sys.argv[1], "w", encoding="utf-8") as out:
    json.dump({"issues": issues, "prs": {}}, out)
PY

# --- end to end --------------------------------------------------------------

# From a LINKED worktree: the plan must land in the main checkout's status dir.
test_end_to_end_from_a_linked_worktree() {
    # The first write in a repo: no status dir exists yet.
    assert_true "[ ! -e '$STATUS' ]" "the status dir is absent before init"
    run_in "$LINKED" "$TRACKS" init --from "$COMPOSED"
    assert_equals "0" "$RC" "init writes the plan ($OUT)"
    assert_file_exists "$PLAN" "the plan is in the main checkout's status dir"
    assert_true "[ ! -e '$LINKED/.worktrees' ]" "nothing was written in the worktree"
    run_in "$LINKED" "$TRACKS" advance 0 1
    run_in "$LINKED" "$TRACKS" advance 1 10
    assert_equals "0" "$RC" "advance dispatches a lane ($OUT)"
    run_in "$LINKED" "$TRACKS" --meta "$META" place 7 --after-source
    assert_contains "$OUT" "position=2" "place puts a follow-up after its source"
    run_in "$LINKED" "$TRACKS" --meta "$META" batch 3 4
    assert_contains "$OUT" "members=#3, #4" "batch records its members"
    local before
    before="$(command cksum <"$PLAN")"
    run_in "$LINKED" "$TRACKS" --meta "$META" rebalance
    assert_contains "$OUT" "result=proposed" "rebalance proposes for the drained lane"
    assert_equals "$before" "$(command cksum <"$PLAN")" "a proposal writes nothing"
    local shown="${OUT##*proposal=}"
    run_in "$LINKED" "$TRACKS" --meta "$META" rebalance --apply --expect "${shown%%[!0-9a-f]*}"
    assert_contains "$OUT" "result=applied" "rebalance --apply moves the block"
    run_in "$LINKED" "$TRACKS" --meta "$META" status
    assert_equals "0" "$RC" "status reads the result"
    assert_contains "$OUT" "lane 1: head #10 (in-flight), 2 left" "the lane was refilled"
}

# --- wrapper -----------------------------------------------------------------

test_status_dir_overrides() {
    local abs="$SANDBOX/abs" own="$SANDBOX/own"
    command mkdir -p "$abs" "$own" "$SANDBOX/plain"
    run_in "$REPO" env GOLEM_STATUS_DIR="$abs" "$TRACKS" init --from "$COMPOSED"
    assert_file_exists "$abs/tracks.json" "an absolute GOLEM_STATUS_DIR is used ($OUT)"
    run_in "$SANDBOX/plain" "$TRACKS" --status-dir "$own" init --from "$COMPOSED"
    assert_file_exists "$own/tracks.json" "--status-dir works outside a repo ($OUT)"
    run_in "$SANDBOX/plain" "$TRACKS" status
    assert_equals "3" "$RC" "no repo and no --status-dir is exit 3"
    assert_contains "$OUT" "pass --status-dir" "and the message says what to do"
}

test_exit_codes() {
    local dir="$SANDBOX/codes"
    command mkdir -p "$dir"
    run_in "$REPO" "$TRACKS" --help
    assert_equals "0" "$RC" "--help is 0"
    run_in "$REPO" "$TRACKS" --status-dir "$dir" no-such-command
    assert_equals "2" "$RC" "usage is 2"
    run_in "$REPO" "$TRACKS" --status-dir "$dir" note x
    assert_equals "3" "$RC" "a missing plan is 3"
    command cp "$COMPOSED" "$dir/tracks.json"
    run_in "$REPO" "$TRACKS" --status-dir "$dir" advance 0 99
    assert_equals "1" "$RC" "a refusal is 1"
    run_in "$REPO" "$TRACKS" --status-dir "$dir" --meta "$dir/absent" status
    assert_equals "4" "$RC" "missing metadata is 4"
    printf '{ nope' >"$dir/tracks.json"
    run_in "$REPO" "$TRACKS" --status-dir "$dir" note x
    assert_equals "3" "$RC" "a malformed plan is 3"
    assert_equals "{ nope" "$(command cat "$dir/tracks.json")" "and is left alone"
}

test_old_python_is_refused() {
    local bin="$SANDBOX/bin"
    command mkdir -p "$bin"
    printf '#!%s\nexit 1\n' "$(command -v bash)" >"$bin/python3"
    command chmod +x "$bin/python3"
    run_in "$REPO" env PATH="$bin:$PATH" "$TRACKS" status
    assert_equals "3" "$RC" "an unusable python3 is exit 3"
    assert_contains "$OUT" "needs python3 >= 3.11" "and is named"
}

# The wrapper picks the forge from the remote and passes on the branch prefix.
test_forge_and_branch_prefix_reach_the_tool() {
    local lab="$SANDBOX/lab" bin="$SANDBOX/lab-bin" dir="$SANDBOX/lab-status" calls
    command mkdir -p "$bin" "$dir"
    in_dir "$SANDBOX" git init -q "$lab"
    in_dir "$lab" git remote add origin https://gitlab.com/o/r.git
    printf '%s\n' '{"tracks": [{"lane": 0, "issues": [1], "head": 1}]}' >"$dir/tracks.json"
    command cat >"$bin/glab" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >>"$SANDBOX/glab.calls"
case "\$*" in
*merge_requests*) echo '[]' ;;
*) echo '[{"iid": 1, "state": "opened", "labels": [], "description": ""}]' ;;
esac
STUB
    command chmod +x "$bin/glab"
    run_in "$lab" env PATH="$bin:$PATH" GOLEM_BRANCH_PREFIX=work/ \
        "$TRACKS" --status-dir "$dir" status
    assert_equals "0" "$RC" "status reads a GitLab remote through glab ($OUT)"
    calls="$(command cat "$SANDBOX/glab.calls" 2>/dev/null || true)"
    assert_contains "$calls" "source_branch=work%2F1" "with the configured branch prefix"
}

# --- docs name no other writer -----------------------------------------------

# Prints FILE:LINE for each markdown block that has tracks.json written by
# something other than tracks.sh. A block is a fenced code block, or a run of
# non-blank lines outside one.
#   code block: names tracks.json and moves, copies, tees or redirects a file.
#   prose:      names tracks.json beside a write verb, without naming tracks.sh.
other_writers() {
    command awk '
        function check(   text) {
            text = tolower(block)
            block = ""
            if (text !~ /tracks\.json/) return
            if (code) {
                gsub(/[0-9]?>+ *(\/dev\/null|&[0-9])/, "", text)
                if (text !~ /(^|[^a-z_-])(mv|cp|tee|sponge|sed -i|truncate) |>/) return
            } else {
                if (text ~ /tracks\.sh/) return
                if (text !~ verbs) return
            }
            print file ":" start
        }
        BEGIN {
            verbs = "(^|[^a-z])(write|writes|writing|written|edit|edits|editing|" \
                "stamp|stamps|stamping|append|appends|appending|update|updates|" \
                "updating|persist|persists|persisting|advance|advances|advancing|" \
                "flip|flips|modify|modifies|record|records|recording|jq)([^a-z]|$)"
        }
        FNR == 1 { if (NR > 1) check(); code = 0; file = FILENAME }
        /^[ \t>]*(```|~~~)/ { check(); code = !code; next }
        !code && /^[ \t]*$/ { check(); next }
        { if (block == "") start = FNR; block = block "\n" $0 }
        END { check() }
    ' "$@"
}

test_doc_scan_fires() {
    local f="$SANDBOX/doc.md" case_name body
    while IFS='|' read -r case_name body; do
        printf '%b\n' "$body" >"$f"
        assert_equals "$f:${case_name%% *}" "$(other_writers "$f")" "flags: ${case_name#* }"
    done <<'CASES'
1 a prose instruction|Write the composition to `.status/tracks.json`.
1 a verb on another line of the paragraph|advancing that\nlane in `tracks.json`.
2 a jq edit|```bash\njq . tracks.json >"$tmp" && mv "$tmp" "$plan"\n```
2 a write after a blank line in the fence|```bash\nplan=tracks.json\n\nmv "$tmp" "$plan"\n```
2 a write in a fence that also runs tracks.sh|```bash\ntracks.sh status\ncp x tracks.json\n```
3 only the offending block|See `tracks.sh`.\n\nAppend a line to `tracks.json`.
CASES
    while IFS='|' read -r case_name body; do
        printf '%b\n' "$body" >"$f"
        assert_equals "" "$(other_writers "$f")" "allows: $case_name"
    done <<'CASES'
prose naming tracks.sh|`tracks.sh init` writes `tracks.json`.
a read in prose|The table is joined from `tracks.json`.
a read in a fence|```bash\njq -e .x tracks.json >/dev/null 2>&1\n```
another file|Write `pool.json`.
CASES
}

test_docs_name_no_other_writer() {
    local docs=() doc naming=0
    while IFS= read -r doc; do
        docs+=("$doc")
        if command grep -F 'tracks.json' "$doc" >/dev/null; then naming=$((naming + 1)); fi
    done < <(command find "$WORKFLOW" -name '*.md' -type f | command sort)
    assert_true "[ $naming -ge 3 ]" "the scan covers the docs that name tracks.json ($naming)"
    assert_equals "" "$(other_writers "${docs[@]}")" \
        "no workflow doc writes tracks.json except through tracks.sh"
}

run_test test_end_to_end_from_a_linked_worktree "end to end, from a linked worktree"
run_test test_status_dir_overrides "status dir: env, flag, and none"
run_test test_exit_codes "exit codes through the wrapper"
run_test test_old_python_is_refused "python older than 3.11 is refused"
run_test test_forge_and_branch_prefix_reach_the_tool "forge and branch prefix reach the tool"
run_test test_doc_scan_fires "the doc scan flags writers and allows readers"
run_test test_docs_name_no_other_writer "docs name no other writer"

generate_report
