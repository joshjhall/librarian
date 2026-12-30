#!/usr/bin/env bash
# lane.sh — the post-merge check, lane refill and run watch (#1777).
#
# The rules are unit-tested in tests/python/test_lane*.py, where the sibling
# scripts are stand-ins. This suite covers what those cannot: the wrapper (what
# it resolves, its refusals, exit codes through a real process) and one run
# through the REAL worktree-new/-rm, golem-launch, golem-owner and tracks.sh.
#
# bash-3.2 clean; no network. gh, tmux and claude are stubs.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
LANE="$SCRIPTS/lane.sh"

if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    echo "validate-lane: needs python3 >= 3.11 (skipping)"
    exit 77
fi

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "lane.sh check, refill and watch (#1777)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/validate-lane.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT
BIN="$SANDBOX/bin"
command mkdir -p "$BIN" "$SANDBOX/home" "$SANDBOX/projects"

# Run from DIR as orchestrator orch-1, with the stubs first on PATH and nothing
# inherited from the golem or the repository that runs this suite. BASH_ENV is
# dropped because a profile it names can undo the PATH.
in_dir() {
    local dir="$1"
    shift
    (cd "$dir" && env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV -uTMUX -uTMUX_PANE -uGOLEM_ID -uGOLEM_REPO \
        -uGOLEM_STATUS_DIR -uGOLEM_WORKTREE_DIR -uGOLEM_BRANCH_PREFIX -uGOLEM_LEVEL \
        -uCLAUDE_CODE_SESSION_ID -uANTHROPIC_AUTH_TOKEN -uANTHROPIC_BASE_URL \
        PATH="$BIN:$PATH" HOME="$SANDBOX/home" STUB="$SANDBOX" GOLEM_BASE_REF=HEAD \
        OP_SECRETS_CACHE="$SANDBOX/no-cache" CLAUDE_PROJECTS_DIR="$SANDBOX/projects" \
        GOLEM_SKIP_PLUGIN_CHECK=1 GOLEM_SKIP_VERSION_CHECK=1 GOLEM_SKIP_CLAUDE_PATH_CHECK=1 \
        GOLEM_ORCHESTRATOR=orch-1 GOLEM_CARGO_CACHE_DIR="$SANDBOX/none" \
        GOLEM_UV_CACHE_DIR="$SANDBOX/none" "$@")
}

# Sets RC and OUT (stdout and stderr together).
run_in() {
    RC=0
    OUT="$(in_dir "$@" 2>&1)" || RC=$?
}

# gh: every issue is closed except those in $STUB/open; the PR of issue N is
# merged at the commit in $STUB/head-N, and absent without that file.
command cat >"$BIN/gh" <<'STUB'
#!/usr/bin/env python3
import json, os, pathlib, re, sys
stub = pathlib.Path(os.environ["STUB"])
if (stub / "gh-down").exists():
    sys.exit("gh: no network")
query = sys.argv[-1]
# gh >= 2.106 hints on stderr even on success; no parse may read it (#1302).
print("hint: use this instead of polling:\n    gh event listen --resource x", file=sys.stderr)
opened = (stub / "open").read_text().split()
repo = {"nameWithOwner": "o/r"}
for n in re.findall(r"\bi(\d+):issue\(", query):
    repo["i" + n] = {
        "state": "OPEN" if n in opened else "CLOSED", "body": "",
        "createdAt": "2026-12-01T10:00:00Z", "closedAt": None,
        "labels": {"nodes": []},
        "blockedBy": {"pageInfo": {"hasNextPage": False}, "nodes": []}}
for n in re.findall(r"\bp(\d+):pullRequests\(", query):
    repo["r" + n] = None
    head = stub / ("head-" + n)
    nodes = []
    if head.exists():
        sha = head.read_text().strip()
        check = {"__typename": "CheckRun", "name": "Tier gate", "status": "COMPLETED",
                 "conclusion": "SUCCESS", "startedAt": "2026-12-01T10:00:00Z",
                 "checkSuite": {"app": None, "workflowRun": {
                     "event": "pull_request", "workflow": {"id": "w"}}}}
        # Red, and not the gate: only a check that knows the gate passes this head.
        other = dict(check, name="coverage", conclusion="FAILURE")
        rollup = {"contexts": {"totalCount": 2, "nodes": [check, other]}}
        nodes = [{"number": 40, "state": "MERGED", "isCrossRepository": False,
                  "headRefOid": sha, "mergedAt": "2100-01-01T00:00:00Z",
                  "closedAt": None, "mergeCommit": {"oid": sha},
                  "commits": {"nodes": [{"commit": {
                      "oid": sha, "statusCheckRollup": rollup}}]}}]
    repo["p" + n] = {"totalCount": len(nodes), "nodes": nodes}
if "issues(first" in query:
    repo["issues"] = {"pageInfo": {"hasNextPage": False, "endCursor": None}, "nodes": []}
print(json.dumps({"data": {"repository": repo}}))
STUB

# tmux: sessions are lines of $STUB/sessions, and options are files.
command cat >"$BIN/tmux" <<'STUB'
#!/usr/bin/env python3
import os, pathlib, sys
stub = pathlib.Path(os.environ["STUB"])
listed = stub / "sessions"
names = listed.read_text().split() if listed.exists() else []
command, args = sys.argv[1], sys.argv[2:]
def after(flag):
    return args[args.index(flag) + 1].strip("=:") if flag in args else ""
def option(name):
    return stub / ("opt-" + after("-t") + name.replace("@", "-"))
if command == "-V":
    print("tmux 3.5a")
elif command == "ls":
    print("".join(n + ": 1 windows\n" for n in names), end="")
    sys.exit(0 if names else "no server running on /tmp/tmux-0/default")
elif command == "has-session":
    sys.exit(0 if after("-t") in names else 1)
elif command == "new-session":
    if (stub / "tmux-down").exists():
        sys.exit("tmux: cannot start")
    listed.write_text("\n".join([*names, after("-s")]) + "\n")
    (stub / "tmux-env").write_text("\n".join(sorted(os.environ)))
    (stub / "tmux-args").write_text("\n".join(args))
elif command == "kill-session":
    if after("-t") not in names:
        sys.exit("can't find session: " + after("-t"))
    names.remove(after("-t"))
    listed.write_text("\n".join(names))
elif command == "set-option":
    option(args[-2]).write_text(args[-1])
elif command == "show-options" and option(args[-1]).exists():
    print(option(args[-1]).read_text())
STUB
printf '#!/usr/bin/env sh\nexit 0\n' >"$BIN/claude"
command chmod +x "$BIN/gh" "$BIN/tmux" "$BIN/claude"

REPO="$SANDBOX/repo"
STATUS="$REPO/.worktrees/.status"
in_dir "$SANDBOX" git init -q -b main "$REPO"
command mkdir -p "$REPO/.claude"
printf 'merge_gate_check: Tier gate  # red when narrowed\n' >"$REPO/.claude/ci-tiering.yml"
printf '.worktrees/\n' >"$REPO/.gitignore"
in_dir "$REPO" git add .
in_dir "$REPO" git -c user.name=t -c user.email=t@example.invalid \
    -c commit.gpgsign=false commit -q -m init

plan_head() {
    python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["tracks"][0]["head"])' \
        "$STATUS/tracks.json"
}

# golem_turn N STOP_REASON — the transcript of golem N, whose last message stopped so.
golem_turn() {
    local slug
    slug="$(cd "$REPO/.worktrees/issue-$1" && pwd -P | LC_ALL=C command tr -c 'a-zA-Z0-9\n' '-')"
    command mkdir -p "$SANDBOX/projects/$slug"
    printf '{"type":"assistant","isSidechain":false,"message":{"id":"m","stop_reason":"%s","content":[]}}\n' \
        "$2" >"$SANDBOX/projects/$slug/s.jsonl"
}

# tear_down N — refill names the teardown of finished golem N, and an operator runs it.
tear_down() {
    run_in "$REPO" "$LANE" refill 0
    assert_equals "1" "$RC" "a finished head that is still there stops the refill ($OUT)"
    assert_contains "$OUT" "result=teardown-needed" "and is named"
    assert_true "[ -d '$REPO/.worktrees/issue-$1' ]" "its worktree is left alone"
    assert_contains "$(command cat "$SANDBOX/sessions")" "-$1" "and so is its session"
    run_in "$REPO" bash -c "$(printf '%s\n' "$OUT" | command sed -n 's/^run=//p')"
    assert_equals "0" "$RC" "the command that it prints works ($OUT)"
    assert_true "[ ! -e '$REPO/.worktrees/issue-$1' ]" "and removes the worktree"
}

# golem_waits N — golem N armed a Monitor, was told of an event, and ended its turn.
golem_waits() {
    local slug
    golem_turn "$1" end_turn
    slug="$(cd "$REPO/.worktrees/issue-$1" && pwd -P | LC_ALL=C command tr -c 'a-zA-Z0-9\n' '-')"
    {
        printf '%s\n' '{"type":"assistant","message":{"id":"a","stop_reason":"tool_use","content":[{"type":"tool_use","id":"c1","name":"Monitor","input":{}}]}}' \
            '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"c1"}]},"toolUseResult":{"taskId":"t1","persistent":true}}' \
            '{"type":"user","message":{"content":"<task-notification>\n<task-id>t1</task-id>\n<summary>s</summary>\n</task-notification>"}}'
        command cat "$SANDBOX/projects/$slug/s.jsonl"
    } >"$SANDBOX/waiting.jsonl"
    command mv "$SANDBOX/waiting.jsonl" "$SANDBOX/projects/$slug/s.jsonl"
}

# --- one lane, from its first dispatch to its last teardown ------------------

test_a_lane_end_to_end() {
    printf '1 2\n' >"$SANDBOX/open"
    printf '%s\n' '{"tracks": [{"lane": 0, "issues": [1, 2], "dispatched": false,
        "autonomy_level": 3}]}' >"$SANDBOX/composed.json"
    run_in "$REPO" "$SCRIPTS/tracks.sh" init --from "$SANDBOX/composed.json"
    assert_equals "0" "$RC" "the plan is written ($OUT)"

    # A librarian.toml, and a variable that is exported but empty (#1388).
    command mkdir -p "$SANDBOX/home/.claude"
    printf 'schema_version = 1\n[golem]\nmodel = "file-model"\n[watch]\nwork_max_age = 77\n' \
        >"$SANDBOX/home/.claude/librarian.toml"
    run_in "$REPO" env GOLEM_MODEL= "$LANE" refill 0
    command rm "$SANDBOX/home/.claude/librarian.toml"
    assert_equals "0" "$RC" "a pending lane is started ($OUT)"
    assert_contains "$(command cat "$SANDBOX/tmux-args")" "file-model" "with the model from librarian.toml"
    assert_equals "" "$(command grep -E '^GOLEM_(MODEL|WORK_MAX_AGE)$' "$SANDBOX/tmux-env" || true)" \
        "and no value of that file reaches tmux as the operator's"
    assert_true "[ -d '$REPO/.worktrees/issue-1' ]" "with a real worktree"
    assert_contains "$(command cat "$SANDBOX/sessions")" "-1" "and a session"
    assert_contains "$(command cat "$STATUS/golem-1.json")" '"orchestrator": "orch-1"' \
        "and a status cache that names its owner"
    # A new tmux server keeps this environment for every later session (#1125).
    assert_equals "" "$(command grep -E '^(LANE_|CONTEXT_BUDGET_|GOLEM_STALL_)' "$SANDBOX/tmux-env" || true)" \
        "and no default or private variable of lane.sh reaches tmux"
    assert_contains "$(command cat "$SANDBOX/tmux-env")" "GOLEM_BASE_REF" \
        "while a setting of the operator does"

    # From the golem's own worktree: the main checkout is still the one used.
    run_in "$REPO/.worktrees/issue-1" "$LANE" check 1
    assert_equals "1" "$RC" "an unmerged golem is not safe to tear down ($OUT)"
    assert_contains "$OUT" "reasons=pr-none,issue-open" "and each reason is named"

    in_dir "$REPO" git rev-parse HEAD >"$SANDBOX/head-1"
    printf '2\n' >"$SANDBOX/open"
    run_in "$REPO" "$LANE" check 1
    assert_equals "3" "$RC" "a live session without a transcript is unknown ($OUT)"
    golem_turn 1 tool_use
    run_in "$REPO" "$LANE" check 1
    assert_equals "1" "$RC" "a golem that still works is not torn down ($OUT)"
    assert_contains "$OUT" "reasons=golem-busy" "and is named"
    golem_waits 1
    run_in "$REPO" "$LANE" check 1
    assert_equals "1" "$RC" "nor is one whose Monitor still runs ($OUT)"
    assert_contains "$OUT" "tasks=Monitor:t1" "and the task is named"
    golem_turn 1 end_turn
    run_in "$REPO" "$LANE" check 1
    assert_equals "0" "$RC" "a merged golem is safe ($OUT)"
    assert_contains "$OUT" "ci=passing" "by the merge gate that the repo configures"
    command mv "$REPO/.claude/ci-tiering.yml" "$SANDBOX/tiering.yml"
    printf 'schema_version = 1\n[ci_tiering]\nmerge_gate_check = "Tier gate"\n' >"$REPO/librarian.toml"
    run_in "$REPO" "$LANE" check 1
    assert_equals "0" "$RC" "the same with librarian.toml ($OUT)"
    assert_contains "$OUT" "ci=passing" "which names the gate too (#1388)"
    command rm "$REPO/librarian.toml"
    run_in "$REPO" "$LANE" check 1
    assert_equals "1" "$RC" "control: without either file it is not safe ($OUT)"
    assert_contains "$OUT" "reasons=ci-failing" "because the red gate counts"
    command mkdir "$REPO/.claude/ci-tiering.yml"
    run_in "$REPO" "$LANE" check 1
    assert_equals "3" "$RC" "settings that it cannot read are unknown ($OUT)"
    assert_contains "$OUT" "cannot read .claude/ci-tiering.yml" "and are named"
    command rmdir "$REPO/.claude/ci-tiering.yml"
    command mv "$SANDBOX/tiering.yml" "$REPO/.claude/ci-tiering.yml"

    # A git hook exports GIT_DIR, and `check` must not answer for that repository.
    in_dir "$SANDBOX" git init -q "$SANDBOX/other"
    run_in "$REPO" env GIT_DIR="$SANDBOX/other/.git" "$LANE" check 1
    assert_equals "0" "$RC" "an inherited GIT_DIR changes nothing ($OUT)"
    assert_contains "$OUT" "worktree_head=$(command cat "$SANDBOX/head-1")" \
        "the golem's own worktree was read"

    : >"$SANDBOX/gh-down"
    run_in "$REPO" "$LANE" check 1
    assert_equals "3" "$RC" "a failed gh is unknown ($OUT)"
    run_in "$REPO" "$LANE" refill 0
    assert_equals "3" "$RC" "and refill does nothing then"
    assert_true "[ -d '$REPO/.worktrees/issue-1' ]" "the worktree is still there"
    command rm "$SANDBOX/gh-down"

    run_in "$REPO" env GOLEM_ORCHESTRATOR=orch-2 "$LANE" refill 0
    assert_equals "4" "$RC" "another orchestrator is refused ($OUT)"
    assert_true "[ -d '$REPO/.worktrees/issue-1' ]" "and nothing was torn down"

    tear_down 1

    : >"$SANDBOX/tmux-down"
    run_in "$REPO" "$LANE" refill 0
    assert_equals "5" "$RC" "a failed launch stops the refill ($OUT)"
    assert_contains "$OUT" "step=launch" "and is named"
    assert_equals "1" "$(plan_head)" "the lane was not moved"
    command rm "$SANDBOX/tmux-down"

    run_in "$REPO" "$LANE" refill 0
    assert_equals "0" "$RC" "the same command goes on from there ($OUT)"
    assert_contains "$OUT" "result=refilled" "and refills the lane"
    assert_equals "2" "$(plan_head)" "which moved"

    in_dir "$REPO" git rev-parse HEAD >"$SANDBOX/head-2"
    : >"$SANDBOX/open"
    golem_turn 2 end_turn
    tear_down 2
    run_in "$REPO" "$LANE" refill 0
    assert_equals "0" "$RC" "an empty lane is fine ($OUT)"
    assert_contains "$OUT" "result=drained" "and reported as drained"
    assert_equals "" "$(command cat "$SANDBOX/sessions")" "no session is left"
}

# Runs after the lane above: its head merged, and its session is gone.
test_a_watch_restart_repeats_nothing() {
    run_in "$REPO" "$LANE" watch --once
    assert_equals "0" "$RC" "one poll ($OUT)"
    assert_equals "event=merged golem=golem-2 lane=0 pr=40" "$OUT" "reports the merge"
    run_in "$REPO" "$LANE" watch --once
    assert_equals "0:" "$RC:$OUT" "a restart says nothing"
    : >"$SANDBOX/gh-down"
    run_in "$REPO" "$LANE" watch --once
    assert_equals "3" "$RC" "a poll that could not read the forge is unknown"
    assert_contains "$OUT" "event=unknown source=forge" "and says so"
    command rm "$SANDBOX/gh-down"
}

# Read wrong, the worktree would look absent, and `check` would skip its files.
test_the_operators_worktree_dir_and_prefix_are_used() {
    in_dir "$REPO" git worktree add -q -b work/9 "$REPO/trees/issue-9"
    : >"$REPO/trees/issue-9/new.txt"
    in_dir "$REPO" git rev-parse HEAD >"$SANDBOX/head-9"
    run_in "$REPO" env GOLEM_WORKTREE_DIR=trees GOLEM_BRANCH_PREFIX=work/ "$LANE" check 9
    assert_equals "1" "$RC" "its files are seen ($OUT)"
    assert_contains "$OUT" "/trees/issue-9" "in the operator's worktree dir"
    assert_contains "$OUT" "reasons=worktree-dirty" "and refused"
    assert_contains "$OUT" "local_branch=$(command cat "$SANDBOX/head-9")" "with the operator's prefix"
}

# --- wrapper -----------------------------------------------------------------

test_refusals() {
    local lab="$SANDBOX/lab" old="$SANDBOX/old"
    command mkdir -p "$SANDBOX/plain" "$old"
    run_in "$REPO" "$LANE" --help
    assert_equals "0" "$RC" "--help is 0"
    run_in "$REPO" "$LANE" check
    assert_equals "2" "$RC" "usage is 2"
    run_in "$SANDBOX/plain" "$LANE" check 1
    assert_equals "3" "$RC" "outside a repository is 3"
    in_dir "$SANDBOX" git init -q "$lab"
    in_dir "$lab" git remote add origin https://gitlab.com/o/r.git
    run_in "$lab" "$LANE" check 1
    assert_equals "3" "$RC" "GitLab is 3"
    assert_contains "$OUT" "GitLab is not supported" "and is named"
    printf '#!%s\nexit 1\n' "$(command -v bash)" >"$old/python3"
    command chmod +x "$old/python3"
    run_in "$REPO" env PATH="$old:$PATH" "$LANE" check 1
    assert_equals "3" "$RC" "an unusable python3 is 3"
    assert_contains "$OUT" "needs python3 >= 3.11" "and is named"
}

run_test test_a_lane_end_to_end "a lane from first dispatch to last teardown"
run_test test_a_watch_restart_repeats_nothing "a watch restart repeats nothing"
run_test test_the_operators_worktree_dir_and_prefix_are_used "the operator's worktree dir and branch prefix"
run_test test_refusals "help, usage, no repo, GitLab and old python"

generate_report
