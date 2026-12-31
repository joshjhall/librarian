# shellcheck shell=bash
# ci-full-run-sandbox.sh — the gh/date/sleep stubs and state builders shared by
# validate-ci-full-run.sh, validate-ci-full-run-retry.sh and
# validate-ci-retry-parity.sh. Source it after harness.sh, with CFR set to the
# script under test.
# shellcheck disable=SC2034  # the sourcing suites read SHA_B, OUT, RC and SHA

SB="$(command mktemp -d "${TMPDIR:-/tmp}/ci-full-run-test.XXXXXX")"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"
REAL_SLEEP="$(command -v sleep)"
JQ="$(command -v jq || true)"

SHA_A="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
SHA_B="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# gh stub. State lives in $CFR_SB:
#   heads           one "<sha>" per `pr view` call (the last line repeats)
#   runs.json       the workflow's runs on the SHA (JSON array)
#   runs.next       present: what every listing after the first answers instead
#   runs.late       how many listings runs.next waits for (absent: 1)
#   view.<id>       one JSON object per `run view <id>` call (last repeats)
#   view.<id>.rerun the same, consumed instead once `run rerun <id>` was called
#                   (absent: the re-run never registers, view.<id> keeps going)
#   view.<id>.cancel  the same, once `run cancel <id>` was accepted and until a
#                   re-run (absent: view.<id> keeps going)
#   refuse-cancel   present: `run cancel` exits 1 with this text
#   hang-cancel     present: `run cancel` does not answer
#   jobs.<id>       job names for `run view <id> --json jobs`, one per line
#                   (absent: three NARROWED quality-gates legs + Merge gate).
#                   A name after `skipped:` gets that conclusion, and one after
#                   `queued:` that status and no conclusion.
#   jobs.<id>.next  replaces jobs.<id> after it has been read once
#   jobs.<id>.a<N>  the whole `{"jobs": [...]}` answer for `run view <id> --attempt N
#                   --json jobs` (absent: jobs.<id>, as without --attempt).
#                   jobs.<id>.a<N>.next replaces it after one read
#   raced.<id>      present: the next `run rerun <id>` is refused because someone
#                   else re-ran it first (the attempt still moves:
#                   view.<id>.rerun). Used up by that one refusal.
#   raced-jobs.<id> becomes jobs.<id> at that refusal: the other attempt's jobs
#   fail.<verb>     present: that gh verb exits 1
#   merge           "<mergeable> <mergeStateStatus>" per mergeability read (#1642;
#                   last repeats; absent: MERGEABLE CLEAN; ERR fails the call)
#   hint.<fd>       present: `pr view` prints gh 2.106's `gh event listen` hint
#                   block on fd 2 (stderr, as measured on an open PR) or fd 1
# Every call is logged to gh.log.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${CFR_SB:?}"
jq="${CFR_JQ:?}"
echo "$*" >>"$sb/gh.log"
verb="$1 $2"
jqx="."
ev=""
att=""
prev=""
for a in "$@"; do
    case "$prev" in
        --jq) jqx="$a" ;;
        --event) ev="$a" ;;
        --attempt) att="$a" ;;
    esac
    prev="$a"
done
[ ! -e "$sb/fail.$1-$2" ] || { echo "stub: $verb failed" >&2; exit 1; }
# next_line <file> — consume one line; the last line repeats.
next_line() {
    local n
    n="$(cat "$1.n" 2>/dev/null || echo 1)"
    total="$(wc -l <"$1" | tr -d ' ')"
    [ "$n" -le "$total" ] || n="$total"
    sed -n "${n}p" "$1"
    echo $((n + 1)) >"$1.n"
}
case "$verb" in
    "pr view")
        if [[ "$*" == *mergeable* ]]; then
            m="MERGEABLE CLEAN"
            [ ! -e "$sb/merge" ] || m="$(next_line "$sb/merge")"
            [ "$m" != ERR ] || { echo "stub: mergeability failed" >&2; exit 1; }
            printf '{"headRefOid":"%s","mergeable":"%s","mergeStateStatus":"%s"}\n' \
                "$(head -n 1 "$sb/heads")" "${m% *}" "${m#* }" | "$jq" -r "$jqx"
            exit 0
        fi
        for fd in 1 2; do
            [ -e "$sb/hint.$fd" ] || continue
            {
                echo "hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:"
                echo "    gh event listen --resource https://github.com/o/r/pull/7 --event com.github.pull_request.review.submitted.v1,com.github.pull_request.state.changed.v1"
                echo "  - It prints the first event as a JSON line on stdout and exits; run it again to wait for the next one."
                echo "  - Add \`--timeout\` to stop waiting after a while, for example \`--timeout 30m\`; it then exits with status 8."
            } >&"$fd"
        done
        h="$(next_line "$sb/heads")"
        printf '{"headRefOid":"%s","headRefName":"feature/x"}\n' "$h" | "$jq" -r "$jqx"
        ;;
    "run list")
        # The first runs.late listings answered: later ones read runs.next.
        listed="$(cat "$sb/listed" 2>/dev/null || echo 0)"
        late="$(cat "$sb/runs.late" 2>/dev/null || echo 1)"
        [ "$listed" -lt "$late" ] || [ ! -e "$sb/runs.next" ] || mv "$sb/runs.next" "$sb/runs.json"
        echo $((listed + 1)) >"$sb/listed"
        if [ -n "$ev" ]; then
            "$jq" -r --arg ev "$ev" "map(select(.event == \$ev)) | $jqx" "$sb/runs.json"
        else
            "$jq" -r "$jqx" "$sb/runs.json"
        fi
        ;;
    "run rerun")
        : >"$sb/rerun.$3"
        [ ! -e "$sb/raced.$3" ] || { rm -f "$sb/raced.$3"; [ ! -e "$sb/raced-jobs.$3" ] || mv "$sb/raced-jobs.$3" "$sb/jobs.$3"; echo "stub: run $3 cannot be rerun; it is already running" >&2; exit 1; }
        ;;
    "run cancel")
        [ ! -e "$sb/hang-cancel" ] || exec sleep 60
        [ ! -e "$sb/refuse-cancel" ] || { cat "$sb/refuse-cancel" >&2; exit 1; }
        : >"$sb/cancel.$3"
        ;;
    "run view")
        if [[ "$*" == *"--json jobs"* ]]; then
            if [ -n "$att" ] && [ -e "$sb/jobs.$3.a$att" ]; then
                rc=0
                "$jq" -r "$jqx" "$sb/jobs.$3.a$att" || rc=$?
                [ ! -e "$sb/jobs.$3.a$att.next" ] || mv "$sb/jobs.$3.a$att.next" "$sb/jobs.$3.a$att"
                exit "$rc"
            fi
            {
                if [ -e "$sb/jobs.$3" ]; then
                    cat "$sb/jobs.$3"
                else
                    for sh in 10-portability 20-golem 30-scanners; do
                        echo "Skill/agent quality gates ($sh, narrowed)"
                    done
                    echo "Merge gate"
                fi
            } | "$jq" -R 'if startswith("skipped:") then {name: .[8:], status: "completed", conclusion: "skipped"}
                elif startswith("queued:") then {name: .[7:], status: "queued", conclusion: ""}
                else {name: ., status: "completed", conclusion: "success"} end' |
                "$jq" -rs "{jobs: .} | $jqx"
            [ ! -e "$sb/jobs.$3.next" ] || mv "$sb/jobs.$3.next" "$sb/jobs.$3"
            exit 0
        fi
        f="$sb/view.$3"
        if [ -e "$sb/rerun.$3" ] && [ -e "$f.rerun" ]; then
            f="$f.rerun"
        elif [ -e "$sb/cancel.$3" ] && [ -e "$f.cancel" ]; then
            f="$f.cancel"
        fi
        next_line "$f" | "$jq" -r "$jqx"
        ;;
    *) echo "stub: unexpected gh $*" >&2; exit 1 ;;
esac
STUB

# date: a clock advancing 60 s per call, or state/clock-step s. sleep: instant for the poll and the
# re-run-registration nap, and logged to gh.log so a test can pin where one
# falls; bounded-run's watcher keeps the real one.
command cat >"$STUB_BIN/date" <<'STUB'
#!/usr/bin/env bash
sb="${CFR_SB:?}"
t="$(cat "$sb/clock" 2>/dev/null || echo 1000000)"
echo "$t"
echo $((t + $(cat "$sb/clock-step" 2>/dev/null || echo 60))) >"$sb/clock"
STUB
command cat >"$STUB_BIN/sleep" <<STUB
#!/usr/bin/env bash
case "\$1" in 0 | 5) echo "sleep \$1" >>"\${CFR_SB:?}/gh.log"; exit 0 ;; esac
exec "$REAL_SLEEP" "\$@"
STUB
command chmod +x "$STUB_BIN/gh" "$STUB_BIN/date" "$STUB_BIN/sleep"

# run_json <id> <status> <conclusion> <event> <createdAt>
run_json() {
    command printf '{"databaseId":%s,"status":"%s","conclusion":"%s","event":"%s","createdAt":"%s"}' "$@"
}
view_json() { # view_json <status> <conclusion> [attempt] [sha]
    command printf '{"status":"%s","conclusion":"%s","headSha":"%s","attempt":%s}\n' \
        "$1" "$2" "${4:-$SHA_A}" "${3:-1}"
}

# reset <runs json array> — fresh state, PR head = SHA_A.
reset() {
    command rm -rf "$SB/state"
    command mkdir -p "$SB/state"
    command printf '%s\n' "$SHA_A" >"$SB/state/heads"
    command printf '%s\n' "$1" >"$SB/state/runs.json"
    : >"$SB/state/gh.log"
}

# STDOUT alone is what a piped caller receives; OUT adds stderr.
OUT=""
STDOUT=""
RC=0
run_cfr() {
    RC=0
    STDOUT="$(command env -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" PATH="$STUB_BIN:$PATH" \
        "$CFR" 7 --head "$SHA_A" --workflow ci.yml --interval 0 --rerun-wait 10 "$@" 2>"$SB/stderr")" || RC=$?
    OUT="$STDOUT"$'\n'"$(command cat "$SB/stderr")"
}
gh_log() { command cat "$SB/state/gh.log"; }

need_jq() {
    [ -n "$JQ" ] && return 0
    skip_test "jq not installed — the gh stub applies ci-full-run.sh's --jq with it"
    return 1
}

# legs <id> <mode> — the run's job names, every quality-gates leg in <mode>
# ("" = select reported no mode, ci.yml's 'no-mode').
legs() {
    local sh
    : >"$SB/state/jobs.$1"
    for sh in 10-portability 20-golem 30-scanners; do
        command printf 'Skill/agent quality gates (%s, %s)\n' "$sh" "${2:-no-mode}" >>"$SB/state/jobs.$1"
    done
    command printf 'Merge gate\n' >>"$SB/state/jobs.$1"
}

# The PR's own run, narrowed and therefore red, on attempt 1.
NARROWED_RED="$(run_json 100 completed failure pull_request 2026-12-07T10:00:00Z)"
# narrowed_then <view lines after the re-run...> — run 100 failed on attempt 1;
# once re-run, its views come from the arguments.
narrowed_then() {
    reset "[$NARROWED_RED]"
    view_json completed failure 1 >"$SB/state/view.100"
    : >"$SB/state/view.100.rerun"
    local l
    for l in "$@"; do command printf '%s\n' "$l" >>"$SB/state/view.100.rerun"; done
}

# $SB/repo: a git repo whose commits carry a .claude/ci-tiering.yml, for --base.
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY)
g() {
    command env "${GIT_SCRUB[@]/#/-u}" git -C "$SB/repo" -c user.name=t -c user.email=t@t \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}
# commit_config <text|-> — a commit whose .claude/ci-tiering.yml is <text>
# ("-": no such file). Sets SHA.
commit_config() {
    if [ "$1" = - ]; then
        command rm -rf "$SB/repo/.claude"
    else
        command mkdir -p "$SB/repo/.claude"
        command printf '%s\n' "$1" >"$SB/repo/.claude/ci-tiering.yml"
    fi
    g add -A
    g commit -q --allow-empty -m "$1"
    SHA="$(g rev-parse HEAD)"
}
