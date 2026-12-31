# shellcheck shell=bash
# Shared sandbox plumbing for the ci-wait.sh test fragments (issue #1290 —
# extracted from tests/validate-ci-wait.sh). Sourced, not executed.
#
# Sourced by tests/validate-ci-wait.sh BEFORE its area fragments under
# tests/ci-wait/. Only helpers used by two or more fragments live here; a
# single-area helper stays in its fragment so this library does not accrete
# single-use code. (runs/run_json/runs_calls began as fallback-only helpers in
# #1272; head pinning (#1271) and the rerun cross-check (#1338) reuse them.)
#
# CW is defined by the entry point before it sources this file.

# shellcheck disable=SC2034  # SHA_*/GREEN/OUT/RC are read by the area fragments

SB="$(command mktemp -d)"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
REAL_SLEEP="$(command -v sleep)"

# gh stub: answers each `gh pr checks` call with the next line of $SB/states
# (the last line repeats forever). A line is a JSON check array, or one of the
# control words `ERROR` (exit 1) / `HANG` (never answers). The array is run
# through the SCRIPT'S OWN `--jq` expression with a real jq — an earlier draft
# reduced the arrays in the stub itself, and mutation testing showed the
# reduction under test was then never exercised (flip "empty -> pending" to
# "pass" and every case stayed green). Exit codes mirror gh: 8 when the reduced
# state is pending, 1 when it is fail. Every call is logged so a test can count
# polls.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CIW_SB:?}"
# Hint mode (#1418): with $sb/hint present, EVERY call first writes gh >= 2.106's
# multi-line `hint:` block to stderr — on success, on rc 8/1 answers, and before
# an error diagnostic alike. Real gh varies by version and verb in which ones
# hint; the stub otherwise never writes stderr on success, which is how a merged
# capture went unseen.
[ -f "$sb/hint" ] && printf '%s\n' \
    "hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:" \
    "    gh event listen --resource https://github.com/o/r/pull/7 --event x" \
    "hint: run 'gh help event' for more" >&2
repo=""
expr=""
commit=""
p=""
for a in "$@"; do
    [ "$p" = "--repo" ] && repo="$a"
    [ "$p" = "--jq" ] && expr="$a"
    [ "$p" = "--commit" ] && commit="$a"
    p="$a"
done
# Fallback surface (#1272). `pr view` answers the next line of $sb/heads (last
# repeats) — or the control word VIEWERR — and logs to view.log; `run list`
# logs its --commit to runs.log and runs $sb/runs.<sha> (default `[]`) through
# the SCRIPT'S OWN --jq, for the same reason the checks arrays are.
case "$1 $2" in
    "pr view")
        # The base branch's name (#1870): $sb/base, or main. BASEERR fails. Logged apart.
        case "$*" in *baseRefName*)
            echo "base $repo" >>"$sb/base.log"
            b=main
            [ -f "$sb/base" ] && b="$(cat "$sb/base")"
            [ "$b" = BASEERR ] && { printf 'HTTP 502: bad \033gateway\n' >&2; exit 1; }
            printf '%s\n' "$b"
            exit 0
            ;;
        esac
        # Mergeability read (#1642): the next line of $sb/merge (last repeats),
        # "<mergeable> <mergeStateStatus> [sha]"; the head defaults to the one the
        # last head read answered. MERGEERR fails, MERGEHANG never answers. A HINT: prefix prints gh's hint
        # block on stdout before the answer. A STDERR: prefix succeeds with the
        # answer on stderr and nothing on stdout (#1302). Absent file: MERGEABLE. Logged
        # apart, so it never advances the head sequence.
        case "$*" in *mergeable*)
            echo "merge $repo" >>"$sb/merge.log"
            echo read >>"$sb/order.log" # with the sleep stub's lines: what ran between two reads
            n="$(wc -l <"$sb/merge.log")"; n=$((n))
            m="MERGEABLE CLEAN"
            if [ -f "$sb/merge" ]; then
                total="$(wc -l <"$sb/merge")"; total=$((total))
                [ "$n" -le "$total" ] || n="$total"
                m="$(sed -n "${n}p" "$sb/merge")"
            fi
            [ "$m" = MERGEERR ] && { printf 'HTTP 502: bad \033gateway\n' >&2; exit 1; }
            [ "$m" = MERGEHANG ] && exec sleep 600
            to=1
            case "$m" in STDERR:*) m="${m#STDERR:}"; to=2 ;; esac
            case "$m" in HINT:*)
                m="${m#HINT:}"
                printf '%s\n' "hint: if you need to wait for this pull request, use this instead of polling:" "    gh event listen --event x"
                ;;
            esac
            read -r mg mss oid <<<"$m"
            if [ -z "$oid" ]; then
                v="$(wc -l <"$sb/view.log")"; v=$((v))
                vt="$(wc -l <"$sb/heads")"; vt=$((vt))
                [ "$v" -le "$vt" ] || v="$vt"
                oid="$(sed -n "${v}p" "$sb/heads")"
                oid="${oid#HINT:}"
            fi
            printf '{"headRefOid":"%s","mergeable":"%s","mergeStateStatus":"%s"}' "$oid" "$mg" "$mss" | jq -r "$expr" >&"$to" || exit 4
            exit 0
            ;;
        esac
        echo "view $repo" >>"$sb/view.log"
        n="$(wc -l <"$sb/view.log")"; n=$((n))
        total="$(wc -l <"$sb/heads")"; total=$((total))
        [ "$n" -le "$total" ] || n="$total"
        h="$(sed -n "${n}p" "$sb/heads")"
        [ "$h" = VIEWERR ] && { echo "HTTP 404: Not Found" >&2; exit 1; }
        # HINT:<sha> answers <sha> then gh 2.106's stderr hint block; TWO:<a>:<b>
        # answers two SHA lines. (cur below keys checks on the bare SHA.)
        case "$h" in
            HINT:*)
                echo "${h#HINT:}"
                printf '%s\n' "hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:" \
                    "    gh event listen --resource https://github.com/o/r/pull/7 --event x" >&2
                exit 0
                ;;
            TWO:*) h="${h#TWO:}"; echo "${h%%:*}"; echo "${h#*:}"; exit 0 ;;
        esac
        echo "$h"
        exit 0
        ;;
    "run list")
        echo "$commit $repo" >>"$sb/runs.log"
        f="$sb/runs.$commit"
        [ -f "$f" ] || f="$sb/runs.none"
        case "$(head -c 7 "$f")" in
            RUNERR) echo "HTTP 500: Internal Server Error" >&2; exit 1 ;;
            RUNHANG) exec sleep 600 ;;
        esac
        printf '%s' "$(cat "$f")" | jq -r "$expr" || exit 4
        exit 0
        ;;
esac
echo "call $1 $2 $3" >>"$sb/gh.log" # one line per checks call; --jq is multi-line
printf '%s\n' "$repo" >"$sb/gh.repo" # the last call's --repo value, alone on a line
n="$(wc -l <"$sb/gh.log")"; n=$((n))
total="$(wc -l <"$sb/states")"; total=$((total))
[ "$n" -le "$total" ] || n="$total"
line="$(sed -n "${n}p" "$sb/states")"
# Head-keyed checks (#1271): when $sb/checks.<sha> exists for the head the last
# `pr view` answered, it replaces the states sequence — so an old head can be
# green while the new head has no checks, exactly the post-push race.
v="$(wc -l <"$sb/view.log")"; v=$((v))
vt="$(wc -l <"$sb/heads")"; vt=$((vt))
[ "$v" -le "$vt" ] || v="$vt"
[ "$v" -ge 1 ] || v=1
cur="$(sed -n "${v}p" "$sb/heads")"
cur="${cur#HINT:}"
[ -f "$sb/checks.$cur" ] && line="$(cat "$sb/checks.$cur")"
case "$line" in
    ERROR) echo "HTTP 502: bad gateway" >&2; exit 1 ;;
    BOTH) echo "not-a-word"; echo "HTTP 500: upstream exploded" >&2; exit 1 ;; # text on both streams
    NOCHECKS) echo "no checks reported on the 'feature/x' branch" >&2; exit 1 ;;
    NOCHECKS_RC2) echo "no checks reported on the 'feature/x' branch" >&2; exit 2 ;;
    EMBEDDED) echo "HTTP 500: upstream said no checks reported on the branch" >&2; exit 1 ;;
    HANG) echo "$$" >"$sb/hang.pid"; exec sleep 600 ;; # pid kept across exec: a test can check it was killed
    PAT403) echo "GraphQL: Resource not accessible by personal access token (node.statusCheckRollup.nodes.0.commit.statusCheckRollup.contexts.nodes.0)" >&2; exit 1 ;;
    PAT403_RC2) echo "GraphQL: Resource not accessible by personal access token" >&2; exit 2 ;;
esac
out="$(printf '%s' "$line" | jq -r "$expr")" || exit 4
echo "$out"
case "$out" in
    pending) exit 8 ;;
    fail) exit 1 ;;
esac
STUB

# date stub: `date +%s` returns a clock that advances 300 s per call.
command cat >"$STUB_BIN/date" <<'STUB'
#!/usr/bin/env bash
sb="${CIW_SB:?}"
t="$(cat "$sb/clock" 2>/dev/null || echo 1000000)"
echo "$t"
echo $((t + 300)) >"$sb/clock"
STUB

# sleep stub: a poll interval (0, or 7 where a case checks the spacing) is logged
# to order.log and returns at once; anything else (bounded-run's watcher) gets
# the real sleep so the bound still fires.
command cat >"$STUB_BIN/sleep" <<STUB
#!/usr/bin/env bash
case "\$1" in 0 | 7) echo "sleep \$1" >>"\${CIW_SB:?}/order.log"; exit 0 ;; esac
exec "$REAL_SLEEP" "\$@"
STUB
command chmod +x "$STUB_BIN/gh" "$STUB_BIN/date" "$STUB_BIN/sleep"

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# reset <state-line>... — fresh gh log, clock, and scripted state sequence.
reset() {
    command rm -f "$SB/gh.log" "$SB/clock" "$SB/view.log" "$SB/runs.log" "$SB"/runs.* "$SB"/checks.* "$SB/hint" "$SB/hang.pid" "$SB/merge" "$SB/merge.log" "$SB/order.log" "$SB/base" "$SB/base.log"
    : >"$SB/gh.log"
    : >"$SB/view.log"
    : >"$SB/runs.log"
    command printf '[]\n' >"$SB/runs.none"
    command printf '%s\n' "$SHA_A" >"$SB/heads"
    command printf '%s\n' "$@" >"$SB/states"
}

# cw_env [VAR=val]... <cmd>... — run under the stubs. -uBASH_ENV is
# load-bearing: in the devcontainer BASH_ENV sources a profile that rebuilds
# PATH, which silently drops $STUB_BIN and lets the REAL gh answer — every case
# then reads a live PR (same reason as tests/lib/golem-sandbox.sh).
#
# It runs from CIW_CWD (default $SB, not a git repo): ci-wait.sh reads the settings
# of the repo it runs in (#1342), so inheriting the runner's cwd would apply THIS
# repo's declaration to every case.
# The GIT_* scrub matters for the same reason: a hook-exported GIT_DIR would
# point that lookup at the repo running the suite, whatever the cwd.
CIW_CWD=""
CIW_GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
cw_env() {
    (cd "${CIW_CWD:-$SB}" && command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" \
        CIW_SB="$SB" PATH="$STUB_BIN:$PATH" "$@")
}

# run_cw <args>... — run the waiter under the stubs; sets OUT and RC.
OUT=""
RC=0
run_cw() {
    RC=0
    OUT="$(cw_env "$CW" "$@" --interval 0 2>&1)" || RC=$?
}

val() {
    command printf '%s\n' "$2" | command grep "^$1=" | command sed "s/^$1=//"
}

polls() {
    command wc -l <"$SB/gh.log" | command tr -d ' '
}

# Every case that feeds the stub a check array needs jq, because the stub applies
# the script's own reduction with it. Without jq they skip VISIBLY, never pass.
need_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    skip_test "jq not installed — the gh stub cannot apply ci-wait.sh's --jq"
    return 1
}

# runs <sha> <json-array> — script the Actions runs `gh run list` sees for a SHA.
runs() {
    command printf '%s\n' "$2" >"$SB/runs.$1"
}

# run_json <workflow> <createdAt> <status> [conclusion] [workflow-id] — one run
# object. The id defaults to 1: runs of one name are one workflow file unless a
# test says otherwise.
run_json() {
    command printf '{"workflowName":"%s","workflowDatabaseId":%s,"createdAt":"%s","status":"%s","conclusion":"%s"}' \
        "$1" "${5:-1}" "$2" "$3" "${4:-}"
}

runs_calls() {
    command wc -l <"$SB/runs.log" | command tr -d ' '
}

# assert_refused <label> — (shared by 40-rerun-cross-check and 50-repo-config) the run was #1347's refusal, not some other exit 3:
# exit 3, the refusal's own message naming the opt-in, no verdict on stdout,
# and no Actions run read (it refuses at the switch).
assert_refused() {
    assert_exit 3 "$RC" "$1: fails closed"
    assert_contains "$OUT" "cannot be verified — refusing" "$1: it is the #1347 refusal"
    assert_contains "$OUT" "--allow-unverified-required" "$1: the refusal names the opt-in"
    assert_not_contains "$OUT" "result=" "$1: no verdict reaches stdout"
    assert_equals "0" "$(runs_calls)" "$1: refused at the switch, before any run is read"
}

# A green check list — head pinning (#1271) and the rerun cross-check (#1338)
# both script it per head.
GREEN='[{"bucket":"pass"}]'

# --- Repo config (50-repo-config.sh, 55-base-config.sh) ---------------------------

ONLY_BUILD='[{"bucket":"pass","name":"build"}]'
WITH_GATE='[{"bucket":"pass","name":"build"},{"bucket":"pass","name":"Merge gate"}]'

cfg_git() {
    command env -uBASH_ENV "${CIW_GIT_SCRUB[@]/#/-u}" git -C "$CFG_MAIN" \
        -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1
}

# cfg_base [FILE BODY]... — commit these files, and no others, to the main checkout and
# make that commit the base, origin/main. The linked worktree, the PR's checkout, stays
# as it was.
cfg_base() {
    command rm -rf "${CFG_MAIN:?}/.claude" "${CFG_MAIN:?}/librarian.toml" "${CFG_MAIN:?}/.librarian.toml"
    while [ "$#" -gt 0 ]; do
        command mkdir -p "$CFG_MAIN/$(command dirname "$1")"
        command printf '%s\n' "$2" >"$CFG_MAIN/$1"
        shift 2
    done
    cfg_git add -A && cfg_git commit -q --allow-empty -m base &&
        cfg_git update-ref refs/remotes/origin/main HEAD
}

# mk_base_repo [FILE BODY]... — a sandbox repo whose base branch holds these files, with
# a linked worktree of the same commit. Its remote does not exist, so a case that
# fetches by mistake fails. Sets CFG_MAIN and CFG_WT. Asserts that it worked: a sandbox
# that could not be built must FAIL the case, never return early as a silent pass.
mk_base_repo() {
    local rc=0
    CFG_MAIN="$(command mktemp -d "$SB/cfg.XXXXXX")"
    CFG_WT="$CFG_MAIN.wt"
    { cfg_git init -q && cfg_git remote add origin "$SB/no-such-remote" &&
        cfg_base "$@" && cfg_git worktree add -q -b wt "$CFG_WT"; } || rc=$?
    assert_exit 0 "$rc" "sandbox repo + linked worktree built"
    return "$rc"
}

# mk_cfg <yml-body> — mk_base_repo with that .claude/ci-wait.yml.
mk_cfg() { mk_base_repo .claude/ci-wait.yml "$1"; }

# run_cfg <cwd> <env-assignments>... -- <args>... — run_cw from <cwd>, with the
# opt-in and declaration envs scrubbed so an operator's exports cannot decide, and a
# HOME of its own, so that the operator's librarian.toml cannot either.
run_cfg() {
    local cwd="$1" envs=()
    shift
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
        envs+=("$1")
        shift
    done
    [ "$#" -gt 0 ] || {
        command printf 'run_cfg: missing the -- separator\n' >&2
        return 2
    }
    shift
    RC=0
    OUT="$(CIW_CWD="$cwd" cw_env env -uLIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED \
        -uLIBRARIAN_CI_WAIT_REQUIRED_CHECKS -uLIBRARIAN_CI_WAIT_IGNORED_CHECKS \
        -uCLAUDE_CONFIG_DIR HOME="$SB" \
        ${envs[@]+"${envs[@]}"} "$CW" "$@" --interval 0 2>&1)" || RC=$?
}
