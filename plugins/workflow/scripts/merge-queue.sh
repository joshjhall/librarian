#!/usr/bin/env bash
# merge-queue — the rebase-retry + cross-golem serialization primitives behind
# ship-issue's L3-L4 merge step (issue #1277).
#
# THE PROBLEM. When `main` only takes up-to-date (fast-forward / "require branch
# up to date") merges, every merge by one golem makes every other open PR fall
# BEHIND. GitLab reports `need_rebase` / `422 Branch cannot be merged`, GitHub
# `mergeStateStatus: BEHIND`. The merge step used to treat that refusal as a
# dead-end, so an L3 golem stopped for a human on what is a mechanical event; in
# electric-monk/octarine !832 it took four manual rebase -> push -> full-CI
# cycles (about 7 hours) because each cycle lost the race to a different golem.
#
# This script owns the mechanical parts so the prose (ship-issue/merge-step.md)
# is a sequence of single literal commands a worktree-isolated session can run
# (next-issue/worktree-safe-recipes.md, Pattern 1: run bare, read key=value).
#
# Subcommands:
#   classify <pr> [--platform P]       why is this PR not merged?
#   native <base> [--platform P]       does the forge serialize for us?
#   acquire <issue> [--owner-pid N] [--wait S] [--poll S] [--lock-dir D]
#   release <issue> [--owner-pid N] [--lock-dir D]
#   status [--lock-dir D]
#   rebase <base> [--remote R]         local rebase + --force-with-lease push
#   arm <pr> --head SHA --base REF [--platform P]
#                                      enable auto-merge, then READ IT BACK
#   armed <pr> [--platform P]          read-only: will the forge merge it itself?
#
# --platform is github|gitlab; omitted, it is detected by forge-platform.sh's
# fp_detect (host-only `gitlab.` match); no remote at all is exit 2.
#
# `arm` merges with the repo's merge.method (delivery-policy.sh, #1386), and only what
# its merge.closing_keywords lets through (closing-keywords.sh, #1911).
#
# Exit codes: 0 success; 1 the negative answer the caller branches on (lock
# busy, rebase conflict, release refused, auto-merge not armed); 2 usage error;
# 3 environment/forge failure — fail loud, NEVER read as success; 4 push refused
# by the lease; 5 rebase would drop commit signatures (nothing pushed).
#
# WHAT IS DELIBERATELY NOT HERE: a server-side rebase. `gh pr update-branch`,
# `glab mr rebase` and `glab mr merge --rebase` all rewrite the branch on the
# forge, which strips the author's commit signatures (AC5). The only rebase this
# file performs is a local `git rebase`, so `commit.gpgsign` re-signs, and the
# rebase subcommand refuses to push a result that lost signatures the branch had.
#
# Bash-3.2 clean, BSD-tool clean (CLAUDE.md § Runtime policy): no flock (absent
# on macOS) — the lock is an atomic mkdir.

set -uo pipefail

_BIN_CANDIDATE_DIRS="/usr/bin /bin /usr/local/bin /opt/homebrew/bin /sbin /usr/sbin"
_bin() {
    _br="$(command -v "$1" 2>/dev/null || true)"
    if [ -z "$_br" ]; then
        for _bd in $_BIN_CANDIDATE_DIRS; do
            [ -x "$_bd/$1" ] && {
                _br="$_bd/$1"
                break
            }
        done
    fi
    printf '%s' "${_br:-$1}"
}
CAT="$(_bin cat)"
DATE="$(_bin date)"
DIRNAME="$(_bin dirname)"
BASENAME="$(_bin basename)"
MKDIR="$(_bin mkdir)"
MV="$(_bin mv)"
RM="$(_bin rm)"
PS="$(_bin ps)"
UNAME="$(_bin uname)"
FIND="$(_bin find)"
SLEEP="$(_bin sleep)"
MKTEMP="$(_bin mktemp)"
GREP="$(_bin grep)"
TR="$(_bin tr)"

SCRIPT_DIR="$(cd "$("$DIRNAME" "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || exit 3
# shellcheck source=./forge-platform.sh
. "$SCRIPT_DIR/forge-platform.sh"

# Fail loud on a poisoned tunable rather than letting arithmetic misread it.
for _v in MERGE_QUEUE_MAX_ATTEMPTS MERGE_QUEUE_LOCK_MAX_AGE MERGE_QUEUE_WAIT \
    MERGE_QUEUE_UNKNOWN_POLLS MERGE_QUEUE_UNKNOWN_SLEEP; do
    case "${!_v}" in
        '' | *[!0-9]*)
            printf 'merge-queue: %s must be a non-negative integer, got %s\n' "$_v" "${!_v}" >&2
            exit 2
            ;;
    esac
done

usage() {
    "$CAT" >&2 <<'EOF'
usage: merge-queue.sh <subcommand> [args]
  classify <pr> [--platform github|gitlab]
  native <base> [--platform github|gitlab]
  acquire <issue> [--owner-pid N] [--wait S] [--poll S] [--lock-dir D]
  release <issue> [--owner-pid N] [--lock-dir D]
  status [--lock-dir D]
  rebase <base> [--remote R]
  arm <pr> --head SHA --base REF [--platform github|gitlab]
  armed <pr> [--platform github|gitlab]
EOF
    exit 2
}

die() {
    printf 'merge-queue: %s\n' "$1" >&2
    exit "${2:-3}"
}

is_uint() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    return 0
}

# --- platform ----------------------------------------------------------------

# detect_platform — github|gitlab via forge-platform.sh's fp_detect (#1471):
# origin by name, else the first `git remote -v` line; host-only `gitlab.`.
# No remote at all prints nothing (resolve_platform then dies, exit 2): there is
# nothing to merge against. An unrecognised host assumes GitHub, but says so on
# stderr, so a self-hosted GitLab whose host lacks `gitlab.` is diagnosable.
detect_platform() {
    local url host
    url="$(fp_remote_url)"
    [ -n "$url" ] || return 0
    host="$(fp_remote_host "$url")"
    case "$(fp_platform_of_host "$host")" in
        glab) printf 'gitlab' ;;
        *)
            case "$host" in
                github.com | *.github.com | ghe.* | *.ghe.*) ;;
                # The host comes from git config: strip control bytes so a
                # crafted remote cannot write terminal escapes to stderr.
                *) printf 'merge-queue: unrecognised forge host %s; assuming GitHub (gh)\n' "${host//[[:cntrl:]]/?}" >&2 ;;
            esac
            printf 'github'
            ;;
    esac
}

resolve_platform() {
    local p="$1"
    [ -n "$p" ] || p="$(detect_platform)"
    case "$p" in
        github | gitlab) printf '%s' "$p" ;;
        *) die "cannot detect platform: no git remote; pass --platform github|gitlab" 2 ;;
    esac
}

# json_field <json> <key> — the scalar value of the FIRST "key": value pair, with
# surrounding quotes dropped. A pure-bash/BSD-grep read so the GitLab path needs
# no jq (glab's own JSON output is all it parses). Returns empty when absent.
json_field() {
    local json="$1" key="$2" hit
    hit="$(printf '%s' "$json" | "$GREP" -oE "\"$key\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|true|false|null|[0-9]+)" | command head -n 1)"
    [ -n "$hit" ] || return 0
    hit="${hit#*:}"
    hit="${hit#"${hit%%[![:space:]]*}"}"
    hit="${hit#\"}"
    hit="${hit%\"}"
    printf '%s' "$hit"
}

# --- classify ----------------------------------------------------------------
#
# state= merged | behind | conflict | blocked | clean | unknown
#
# `behind` is the ONLY state the merge step retries. Everything else keeps its
# old dead-end meaning — and `unknown` (an unreadable or not-yet-computed answer)
# is deliberately NOT behind: retrying on a guess would rebase and force-push a
# branch for a refusal we never identified.

# GitHub computes mergeStateStatus lazily: the first read after the base moves
# answers UNKNOWN, and a read seconds later answers BEHIND (measured live,
# #1316 — the race's very first classify read OPEN/UNKNOWN/UNKNOWN). Routing
# that first read to the dead-end would stop a golem on exactly the mechanical
# event this script exists to absorb, so an OPEN+UNKNOWN answer is re-read a
# bounded number of times. Only once the polls run out does it stay `unknown`.
classify_github() {
    local pr="$1" out state mss mergeable polls=0
    while :; do
        out="$(command gh pr view "$pr" --json state,mergeStateStatus,mergeable \
            --jq '.state + " " + .mergeStateStatus + " " + .mergeable' 2>/dev/null)" ||
            die "gh pr view $pr failed"
        state="$(printf '%s' "$out" | command awk '{print $1}')"
        mss="$(printf '%s' "$out" | command awk '{print $2}')"
        mergeable="$(printf '%s' "$out" | command awk '{print $3}')"
        [ "$state" = OPEN ] && [ "$mss" = UNKNOWN ] || break
        [ "$polls" -lt "$MERGE_QUEUE_UNKNOWN_POLLS" ] || break
        polls=$((polls + 1))
        "$SLEEP" "$MERGE_QUEUE_UNKNOWN_SLEEP"
    done
    printf 'raw=%s/%s/%s\nunknown_polls=%s\n' "${state:--}" "${mss:--}" "${mergeable:--}" "$polls"
    case "$state" in
        MERGED)
            printf 'state=merged\n'
            return
            ;;
        CLOSED)
            printf 'state=blocked\n'
            return
            ;;
        OPEN) ;;
        *)
            printf 'state=unknown\n'
            return
            ;;
    esac
    if [ "$mergeable" = "CONFLICTING" ] || [ "$mss" = "DIRTY" ]; then
        printf 'state=conflict\n'
        return
    fi
    case "$mss" in
        BEHIND) printf 'state=behind\n' ;;
        CLEAN | HAS_HOOKS | UNSTABLE) printf 'state=clean\n' ;;
        BLOCKED | DRAFT) printf 'state=blocked\n' ;;
        *) printf 'state=unknown\n' ;;
    esac
}

classify_gitlab() {
    local pr="$1" out state dms
    out="$(command glab api "projects/:id/merge_requests/$pr" 2>/dev/null)" ||
        die "glab api merge_requests/$pr failed"
    state="$(json_field "$out" state)"
    dms="$(json_field "$out" detailed_merge_status)"
    printf 'raw=%s/%s\n' "${state:--}" "${dms:--}"
    case "$state" in
        merged)
            printf 'state=merged\n'
            return
            ;;
        closed | locked)
            printf 'state=blocked\n'
            return
            ;;
        opened) ;;
        *)
            printf 'state=unknown\n'
            return
            ;;
    esac
    case "$dms" in
        need_rebase) printf 'state=behind\n' ;;
        conflict | broken_status) printf 'state=conflict\n' ;;
        mergeable) printf 'state=clean\n' ;;
        checking | unchecked | preparing | '') printf 'state=unknown\n' ;;
        *) printf 'state=blocked\n' ;;
    esac
}

cmd_classify() {
    local pr="" platform=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --platform)
                platform="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                pr="$1"
                shift
                ;;
        esac
    done
    is_uint "$pr" || usage
    platform="$(resolve_platform "$platform")" || exit $?
    # max_attempts rides along so the prose reads the cap from output rather than
    # from an env var the agent's shell may not carry.
    printf 'platform=%s\nmax_attempts=%s\n' "$platform" "$MERGE_QUEUE_MAX_ATTEMPTS"
    if [ "$platform" = github ]; then classify_github "$pr"; else classify_gitlab "$pr"; fi
}

# --- native ------------------------------------------------------------------
#
# native= github-merge-queue | gitlab-merge-train | none, plus probe=ok|failed.
# A failed probe answers `none`: falling back to our own lock is the SAFE
# direction (it only costs serialization the forge would have done anyway),
# whereas a false `queue` would skip the lock and race again.

cmd_native() {
    local base="" platform="" out repo_slug owner name
    while [ $# -gt 0 ]; do
        case "$1" in
            --platform)
                platform="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                base="$1"
                shift
                ;;
        esac
    done
    [ -n "$base" ] || usage
    platform="$(resolve_platform "$platform")" || exit $?
    if [ "$platform" = github ]; then
        repo_slug="$(command gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)" || repo_slug=""
        owner="${repo_slug%%/*}"
        name="${repo_slug#*/}"
        if [ -z "$repo_slug" ] || [ "$owner" = "$repo_slug" ]; then
            printf 'native=none\nprobe=failed\n'
            return 0
        fi
        # shellcheck disable=SC2016 # GraphQL variables, not shell expansions
        if out="$(command gh api graphql \
            -f query='query($o:String!,$n:String!,$b:String!){repository(owner:$o,name:$n){mergeQueue(branch:$b){id}}}' \
            -f o="$owner" -f n="$name" -f b="$base" \
            --jq '.data.repository.mergeQueue.id // ""' 2>/dev/null)"; then
            if [ -n "$out" ]; then
                printf 'native=github-merge-queue\nprobe=ok\n'
            else
                printf 'native=none\nprobe=ok\n'
            fi
        else
            printf 'native=none\nprobe=failed\n'
        fi
    else
        if out="$(command glab api "projects/:id" 2>/dev/null)"; then
            if [ "$(json_field "$out" merge_trains_enabled)" = true ]; then
                printf 'native=gitlab-merge-train\nprobe=ok\n'
            else
                printf 'native=none\nprobe=ok\n'
            fi
        else
            printf 'native=none\nprobe=failed\n'
        fi
    fi
}

# --- the lock ----------------------------------------------------------------
#
# ONE lock per repo, under GOLEM_STATUS_DIR resolved against the MAIN checkout
# (the parent of git's common dir) — never against the caller's worktree, or
# every golem would hold its own private lock and nothing would serialize.
#
# OWNER PID — the defect this design exists to avoid. `acquire` is a
# short-lived process: if the owner file recorded the script's own $$, that pid
# would be dead the moment acquire returned, and the very next golem's dead-pid
# reap would steal the lock — serializing nothing while looking correct. The
# recorded pid must outlive the whole merge attempt, so it is, in order:
#   1. --owner-pid N (the caller knows a long-lived pid);
#   2. the nearest ancestor whose command is `claude` — the golem's session,
#      which lives for the entire attempt;
#   3. 0 — no live owner could be identified, so dead-pid reaping is OFF for this
#      lock and only MERGE_QUEUE_LOCK_MAX_AGE can reap it.
# A pid is reaped only on the host that recorded it: pids are per-host (and
# per-container), so a foreign host's pid says nothing about liveness here.
# tests/validate-merge-queue.sh pins the child-exits-but-lock-holds case.

resolve_lock_dir() {
    local override="$1" common root status
    if [ -n "$override" ]; then
        printf '%s' "$override"
        return
    fi
    common="$(command git rev-parse --git-common-dir 2>/dev/null)" || die "not in a git repository"
    common="$(cd "$common" 2>/dev/null && pwd)" || die "cannot resolve git common dir"
    root="$(golem_root_of_common_dir "$common")"
    status="$GOLEM_STATUS_DIR"
    case "$status" in
        /*) ;;
        *) status="$root/$status" ;;
    esac
    printf '%s/merge-queue.lock' "$status"
}

pid_alive() {
    local pid="$1"
    is_uint "$pid" || return 1
    [ "$pid" -gt 0 ] || return 1
    [ -n "$("$PS" -o pid= -p "$pid" 2>/dev/null)" ]
}

# find_claude_ancestor — walk ppid links from our parent; print the first pid
# whose command basename is `claude`, else nothing. Bounded hop count so a ps
# that misreports a cycle cannot spin forever.
find_claude_ancestor() {
    local pid="$PPID" hops=0 comm
    while [ "$hops" -lt 64 ] && is_uint "$pid" && [ "$pid" -gt 1 ]; do
        comm="$("$PS" -o comm= -p "$pid" 2>/dev/null | "$TR" -d '[:space:]')"
        [ -n "$comm" ] || return 0
        comm="${comm##*/}"
        if [ "$comm" = claude ]; then
            printf '%s' "$pid"
            return 0
        fi
        pid="$("$PS" -o ppid= -p "$pid" 2>/dev/null | "$TR" -d '[:space:]')"
        hops=$((hops + 1))
    done
}

owner_field() {
    local file="$1" key="$2" line
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "$key="*)
                printf '%s' "${line#*=}"
                return 0
                ;;
        esac
    done <"$file"
}

host_id() { "$UNAME" -n 2>/dev/null || printf 'unknown'; }

# lock_stale_reason <lock> — print why the lock is reapable, or nothing.
lock_stale_reason() {
    local lock="$1" owner="$1/owner" epoch pid host now age
    if [ ! -f "$owner" ]; then
        # mkdir landed but the owner write did not (crash between them, or a
        # writer still mid-write). Give a writer a minute before calling it dead.
        if [ -n "$("$FIND" "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
            printf 'no-owner'
        fi
        return 0
    fi
    epoch="$(owner_field "$owner" epoch)"
    pid="$(owner_field "$owner" pid)"
    host="$(owner_field "$owner" host)"
    now="$("$DATE" +%s)"
    if is_uint "$epoch"; then
        age=$((now - epoch))
        if [ "$age" -gt "$MERGE_QUEUE_LOCK_MAX_AGE" ]; then
            printf 'age'
            return 0
        fi
    fi
    if is_uint "$pid" && [ "$pid" -gt 0 ] && [ "$host" = "$(host_id)" ] && ! pid_alive "$pid"; then
        printf 'dead-pid'
    fi
}

# owner_blob <lock-or-aside> — the whole owner file (issue, pid, host, epoch)
# as one comparison token; "-" when absent. Comparing the epoch alone was not
# unique enough: two locks created in the same second compared equal.
owner_blob() {
    if [ -f "$1/owner" ]; then "$CAT" "$1/owner" 2>/dev/null; else printf -- '-'; fi
}

# reap_lock <lock> <judged-blob> — remove a lock judged stale, and NEVER a lock
# that was not the one judged.
#
# Two layers. (1) Reapers serialize on a sibling mutex `<lock>.reaping`
# (atomic mkdir), so two reapers cannot each move the other's fresh lock. A
# mutex older than a minute belongs to a reaper that died mid-reap; it is
# cleared. (2) Under the mutex the lock is renamed aside (atomic) and its owner
# compared with what was judged. Equal: delete. Different — the judged holder
# released and a fresh golem acquired in between — then the aside is a LIVE
# lock: it is restored when the path is free, and otherwise (a third acquirer
# already re-created it) it is left aside, never deleted. `mv` onto an existing
# directory nests rather than failing, so a nested restore is detected and
# undone instead of being swallowed. Prints `reap=` for the caller's log.
reap_lock() {
    local lock="$1" judged="$2" mutex="$1.reaping" aside moved name
    if ! "$MKDIR" "$mutex" 2>/dev/null; then
        if [ -n "$("$FIND" "$mutex" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
            "$RM" -rf "$mutex"
        fi
        printf 'reap=deferred-other-reaper\n'
        return 0
    fi
    aside="$lock.reaped.$$"
    if ! "$MV" "$lock" "$aside" 2>/dev/null; then
        "$RM" -rf "$mutex"
        printf 'reap=gone\n'
        return 0
    fi
    moved="$(owner_blob "$aside")"
    if [ "$moved" = "$judged" ]; then
        "$RM" -rf "$aside"
        printf 'reap=removed\n'
    elif [ ! -e "$lock" ] && "$MV" "$aside" "$lock" 2>/dev/null; then
        name="$("$BASENAME" "$aside")"
        if [ -d "$lock/$name" ]; then
            # Lost the race to a new acquirer: mv nested the live lock INSIDE
            # its directory. Pull it back out and leave it for age reaping.
            "$MV" "$lock/$name" "$aside.displaced" 2>/dev/null || true
            printf 'reap=displaced path=%s\n' "$aside.displaced"
            printf 'merge-queue: WARNING: a live lock was displaced to %s while reaping\n' "$aside.displaced" >&2
        else
            printf 'reap=restored-live\n'
        fi
    else
        "$MV" "$aside" "$aside.displaced" 2>/dev/null || true
        printf 'reap=displaced path=%s\n' "$aside.displaced"
        printf 'merge-queue: WARNING: a live lock was displaced to %s while reaping\n' "$aside.displaced" >&2
    fi
    "$RM" -rf "$mutex"
}

# resolve_owner [explicit-pid] — sets OWNER_PID / OWNER_SRC (flag |
# claude-ancestor | none, pid 0). Shared by acquire and release so both ask the
# same question about who the caller is.
resolve_owner() {
    if [ -n "$1" ]; then
        is_uint "$1" || usage
        pid_alive "$1" || die "--owner-pid $1 is not a live process" 2
        OWNER_PID="$1"
        OWNER_SRC=flag
        return 0
    fi
    OWNER_PID="$(find_claude_ancestor)"
    if [ -n "$OWNER_PID" ]; then
        OWNER_SRC=claude-ancestor
    else
        OWNER_PID=0
        OWNER_SRC=none
    fi
}

# owned_by_caller <lock> <issue> <owner-pid> — the lock is the caller's: same
# issue, same host, and the same NONZERO owner pid. A pid-0 owner identifies no
# session, so it can never be matched — otherwise every unidentified session on
# that issue would "own" it.
owned_by_caller() {
    [ "$(owner_field "$1/owner" issue)" = "$2" ] || return 1
    [ "$3" != 0 ] || return 1
    [ "$(owner_field "$1/owner" pid)" = "$3" ] || return 1
    [ "$(owner_field "$1/owner" host)" = "$(host_id)" ]
}

try_acquire() {
    local lock="$1" issue="$2" pid="$3" src="$4" now body
    "$MKDIR" "$lock" 2>/dev/null || return 1
    now="$("$DATE" +%s)"
    body="$(printf 'issue=%s\npid=%s\npid_source=%s\nhost=%s\nepoch=%s' \
        "$issue" "$pid" "$src" "$(host_id)" "$now")"
    # A reaper may rename the directory between our mkdir and the owner
    # publish (it judged a lock stale; ours, owner-less, reads as "not the
    # judged one" and is restored). Either write can then fail or land in the
    # moved directory. So: never `rm -rf "$lock"` here — that path may by now
    # be a restored LIVE lock — only `rmdir`, which removes an EMPTY directory
    # (our own fresh one) and nothing else; and treat a vanished lock as a lost
    # race to retry, not an environment failure.
    if ! printf '%s\n' "$body" >"$lock/owner.tmp" 2>/dev/null ||
        ! "$MV" "$lock/owner.tmp" "$lock/owner" 2>/dev/null; then
        "$RM" -f "$lock/owner.tmp" 2>/dev/null
        command rmdir "$lock" 2>/dev/null
        # Gone, or now holding SOMEONE's owner file: a race lost to a reaper
        # restore or another acquirer — retry. Only a lock dir still empty
        # after our failed write is a genuine environment failure.
        [ -d "$lock" ] || return 1
        [ ! -f "$lock/owner" ] || return 1
        die "cannot publish lock owner under $lock"
    fi
    # Verify the published owner is ours: the write succeeding proves only
    # that SOME directory got it.
    [ "$(owner_blob "$lock")" = "$body" ] || return 1
    return 0
}

cmd_acquire() {
    local issue="" owner_pid="" wait="$MERGE_QUEUE_WAIT" poll=10 lockdir="" lock src start reason holder judged
    while [ $# -gt 0 ]; do
        case "$1" in
            --owner-pid)
                owner_pid="${2:-}"
                shift 2 || usage
                ;;
            --wait)
                wait="${2:-}"
                shift 2 || usage
                ;;
            --poll)
                poll="${2:-}"
                shift 2 || usage
                ;;
            --lock-dir)
                lockdir="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                issue="$1"
                shift
                ;;
        esac
    done
    is_uint "$issue" || usage
    is_uint "$wait" || usage
    is_uint "$poll" || usage
    [ "$poll" -gt 0 ] || poll=1
    resolve_owner "$owner_pid"
    owner_pid="$OWNER_PID"
    src="$OWNER_SRC"
    lock="$(resolve_lock_dir "$lockdir")" || exit $?
    "$MKDIR" -p "$("$DIRNAME" "$lock")" 2>/dev/null || die "cannot create $("$DIRNAME" "$lock")"
    start="$("$DATE" +%s)"
    while :; do
        # Re-entrant for the same issue: a retry attempt re-acquiring its own
        # lock refreshes the owner IN PLACE (never rm + mkdir, which would open
        # a window for another golem to take it between the two calls).
        # Same issue alone is not ownership: a second session on the same issue
        # (or a leftover run) would take over a live peer's lock. Re-entry needs
        # the same NONZERO owner pid on this host (owned_by_caller).
        if [ -d "$lock" ] && owned_by_caller "$lock" "$issue" "$owner_pid"; then
            printf 'issue=%s\npid=%s\npid_source=%s\nhost=%s\nepoch=%s\n' \
                "$issue" "$owner_pid" "$src" "$(host_id)" "$("$DATE" +%s)" >"$lock/owner.tmp" &&
                "$MV" "$lock/owner.tmp" "$lock/owner" || die "cannot refresh lock owner under $lock"
            printf 'lock=acquired\nreentrant=true\nissue=%s\nowner_pid=%s\npid_source=%s\npath=%s\n' \
                "$issue" "$owner_pid" "$src" "$lock"
            return 0
        fi
        # Snapshot the owner BEFORE judging, so reap compares against exactly
        # the state that was judged stale.
        judged="$(owner_blob "$lock")"
        reason="$(lock_stale_reason "$lock")"
        if [ -d "$lock" ] && [ -n "$reason" ]; then
            printf 'reaped=%s holder=%s\n' "$reason" "$(owner_field "$lock/owner" issue)"
            reap_lock "$lock" "$judged"
        fi
        if try_acquire "$lock" "$issue" "$owner_pid" "$src"; then
            printf 'lock=acquired\nissue=%s\nowner_pid=%s\npid_source=%s\npath=%s\n' \
                "$issue" "$owner_pid" "$src" "$lock"
            return 0
        fi
        if [ $(($("$DATE" +%s) - start)) -ge "$wait" ]; then
            holder="$(owner_field "$lock/owner" issue)"
            printf 'lock=busy\nholder=%s\npath=%s\n' "${holder:--}" "$lock"
            return 1
        fi
        "$SLEEP" "$poll"
    done
}

cmd_release() {
    local issue="" lockdir="" lock holder owner_pid="" rec_pid rec_host
    while [ $# -gt 0 ]; do
        case "$1" in
            --owner-pid)
                owner_pid="${2:-}"
                shift 2 || usage
                ;;
            --lock-dir)
                lockdir="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                issue="$1"
                shift
                ;;
        esac
    done
    is_uint "$issue" || usage
    lock="$(resolve_lock_dir "$lockdir")" || exit $?
    if [ ! -d "$lock" ]; then
        printf 'released=absent\n'
        return 0
    fi
    holder="$(owner_field "$lock/owner" issue)"
    if [ "$holder" != "$issue" ]; then
        printf 'released=refused\nholder=%s\n' "${holder:--}"
        return 1
    fi
    # A lock that records a live identity on this host is released only by
    # that identity — a peer session on the same issue must not drop it. A
    # pid-0 (unidentified) or foreign-host lock can only be matched by issue.
    rec_pid="$(owner_field "$lock/owner" pid)"
    rec_host="$(owner_field "$lock/owner" host)"
    if is_uint "$rec_pid" && [ "$rec_pid" -gt 0 ] && [ "$rec_host" = "$(host_id)" ]; then
        resolve_owner "$owner_pid"
        if [ "$OWNER_PID" != "$rec_pid" ]; then
            printf 'released=refused\nholder=%s\nreason=owner-pid-mismatch\n' "$holder"
            return 1
        fi
    fi
    "$RM" -rf "$lock" || die "cannot remove $lock"
    printf 'released=true\n'
}

cmd_status() {
    local lockdir="" lock now epoch
    while [ $# -gt 0 ]; do
        case "$1" in
            --lock-dir)
                lockdir="${2:-}"
                shift 2 || usage
                ;;
            *) usage ;;
        esac
    done
    lock="$(resolve_lock_dir "$lockdir")" || exit $?
    if [ ! -d "$lock" ]; then
        printf 'lock=free\npath=%s\n' "$lock"
        return 0
    fi
    now="$("$DATE" +%s)"
    epoch="$(owner_field "$lock/owner" epoch)"
    printf 'lock=held\nholder=%s\nowner_pid=%s\npid_source=%s\nage_s=%s\nstale=%s\npath=%s\n' \
        "$(owner_field "$lock/owner" issue)" "$(owner_field "$lock/owner" pid)" \
        "$(owner_field "$lock/owner" pid_source)" \
        "$(is_uint "$epoch" && printf '%s' $((now - epoch)) || printf -- '-')" \
        "$(lock_stale_reason "$lock")" "$lock"
}

# --- rebase ------------------------------------------------------------------

# Signature detection reads the raw commit object's `gpgsig` header (GPG, SSH
# and X.509 signatures all land there; `gpgsig-sha256` in a SHA-256 repo), NOT
# `%G?`. Measured: `%G?` prints N for an SSH-signed commit whenever
# gpg.ssh.allowedSignersFile is unset — the common case — so a %G?-based check
# would read every signed branch as unsigned and the guard would never fire.
commit_signed() {
    command git cat-file commit "$1" 2>/dev/null | command awk '
        /^$/ { exit }
        /^gpgsig(-sha256)? / { found = 1; exit }
        END { exit found ? 0 : 1 }'
}

# signed_summary <range> — prints "<signed> <total>" for the commits in range.
#
# FAILS CLOSED: a rev-list error or an empty range returns non-zero. Reading
# "0 0" there would make a failed pre-read look unsigned (guard off) and a
# failed post-read look fully signed — the guard's only job, done backwards.
signed_summary() {
    local c revs signed=0 total=0
    revs="$(command git rev-list "$1" 2>/dev/null)" || return 1
    [ -n "$revs" ] || return 1
    for c in $revs; do
        total=$((total + 1))
        if commit_signed "$c"; then signed=$((signed + 1)); fi
    done
    printf '%s %s' "$signed" "$total"
}

cmd_rebase() {
    local base="" remote=origin branch pre old_base new_base tmp overlap n sb sa head sig_n sig_t sig_line
    while [ $# -gt 0 ]; do
        case "$1" in
            --remote)
                remote="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                base="$1"
                shift
                ;;
        esac
    done
    [ -n "$base" ] || usage
    # Both reach git as positionals: a leading `-` would parse as an option
    # (`--upload-pack=<cmd>` on fetch runs a command). Refuse, don't escape.
    # A `-`-led <base> never gets here — the parser's `-*) usage` arm rejects
    # it — so only --remote, whose VALUE is taken verbatim, needs the check.
    case "$base$remote" in
        *[[:space:]]*) usage ;;
    esac
    case "$remote" in '' | -*) usage ;; esac
    # <base> reaches `git fetch` as a REFSPEC: `main:refs/heads/x` or `+main:…`
    # would write or force-update a local ref before anything else fails. It
    # must be a plain branch name — check-ref-format rejects `:`, `^`, `~`,
    # `?`, `*`, `[` — and a leading `+` (force) is refused on top.
    case "$base" in +*) usage ;; esac
    command git check-ref-format --branch "$base" >/dev/null 2>&1 || usage
    # And it must NAME a configured remote: a URL or transport-helper form
    # (`ext::<cmd>`) would otherwise reach `fetch` and the force-push verbatim,
    # sending the rewritten branch to an arbitrary destination.
    command git remote get-url "$remote" >/dev/null 2>&1 || {
        printf 'result=unknown-remote\n'
        die "--remote '$remote' is not a configured remote of this repository" 2
    }
    branch="$(command git symbolic-ref --quiet --short HEAD 2>/dev/null)" ||
        die "detached HEAD — check out the PR branch first"
    if [ -n "$(command git status --porcelain --untracked-files=no 2>/dev/null)" ]; then
        printf 'result=dirty\n'
        die "working tree has uncommitted changes; refusing to rebase"
    fi
    pre="$(command git rev-parse HEAD)" || die "cannot read HEAD"
    command git fetch --quiet "$remote" "$base" >/dev/null 2>&1 || {
        printf 'result=fetch-failed\n'
        die "git fetch $remote $base failed"
    }
    new_base="$(command git rev-parse "$remote/$base" 2>/dev/null)" ||
        die "cannot resolve $remote/$base after fetch"
    # The fork point, read AFTER the fetch. An un-rebased branch's merge-base
    # with the fresh base IS its fork point; a pre-fetch read of a stale
    # tracking ref lands earlier and drags upstream commits into the PR's
    # range — inflating overlap, and (upstream squash commits are often
    # forge-signed) faking signed_before=yes into a false signature-lost.
    old_base="$(command git merge-base HEAD "$new_base")" ||
        die "no merge base between HEAD and $remote/$base"
    printf 'branch=%s\npre=%s\nbase_head=%s\n' "$branch" "$pre" "$new_base"

    if [ "$old_base" = "$pre" ]; then
        # HEAD is an ancestor of the fetched base: the branch has no commits of
        # its own (merged upstream by another route). Nothing to rebase or push
        # — a human's call, and not a signature problem.
        printf 'result=empty-branch\nhead=%s\noverlap=no\n' "$pre"
        return 1
    fi

    if [ "$(command git merge-base HEAD "$new_base")" = "$new_base" ]; then
        printf 'result=up-to-date\nhead=%s\noverlap=no\n' "$pre"
        return 0
    fi

    # overlap: did the base advance touch any file this PR changes? Only then
    # can the rebase have changed what the reviewed diff MEANS, so only then does
    # the merge step re-run the adversarial review.
    tmp="$("$MKTEMP" -d "${TMPDIR:-/tmp}/merge-queue.XXXXXX")" || die "mktemp failed"
    command git diff --name-only "$old_base" "$pre" >"$tmp/pr" 2>/dev/null
    command git diff --name-only "$old_base" "$new_base" >"$tmp/base" 2>/dev/null
    n=0
    if [ -s "$tmp/pr" ] && [ -s "$tmp/base" ]; then
        n="$("$GREP" -cFx -f "$tmp/pr" "$tmp/base" 2>/dev/null)" || n=0
        n="$(printf '%s' "$n" | "$TR" -d '[:space:]')"
    fi
    "$RM" -rf "$tmp"
    if [ "${n:-0}" -gt 0 ]; then overlap=yes; else overlap=no; fi

    # Signed-before = ANY commit of the branch was signed: a branch with even
    # one signature is one the author signs, so an unsigned rebase result is a
    # loss. (A wholly unsigned branch has nothing to lose.)
    sig_line="$(signed_summary "$old_base..$pre")" || {
        printf 'result=signature-unreadable\n'
        die "cannot read the branch's commits ($old_base..$pre); refusing to rebase"
    }
    read -r sig_n sig_t <<<"$sig_line"
    if [ "${sig_n:-0}" -gt 0 ]; then sb=yes; else sb=no; fi
    if ! command git rebase --quiet "$new_base" >/dev/null 2>&1; then
        command git rebase --abort >/dev/null 2>&1 || true
        printf 'result=conflict\noverlap=%s\n' "$overlap"
        return 1
    fi
    head="$(command git rev-parse HEAD)"
    if [ "$head" = "$new_base" ]; then
        # Every PR commit was already upstream (patch-equivalent commits are
        # dropped). Pushing would empty the PR — a human's call, not a retry.
        command git reset --quiet --hard "$pre" >/dev/null 2>&1
        printf 'result=empty-after-rebase\nhead=%s\noverlap=%s\n' "$pre" "$overlap"
        return 1
    fi
    sig_line="$(signed_summary "$new_base..$head")" || {
        command git reset --quiet --hard "$pre" >/dev/null 2>&1
        printf 'result=signature-unreadable\nhead=%s\n' "$pre"
        die "cannot read the rebased commits; nothing pushed, HEAD restored"
    }
    read -r sig_n sig_t <<<"$sig_line"
    if [ "${sig_n:-0}" -eq "${sig_t:-0}" ]; then sa=yes; else sa=no; fi
    printf 'signed_before=%s\nsigned_after=%s\n' "$sb" "$sa"
    if [ "$sb" = yes ] && [ "$sa" = no ]; then
        # Restore the pushed state: nothing is lost, `pre` is what the remote has.
        command git reset --quiet --hard "$pre" >/dev/null 2>&1
        printf 'result=signature-lost\nhead=%s\noverlap=%s\n' "$pre" "$overlap"
        return 5
    fi
    if ! command git push --quiet --force-with-lease="refs/heads/$branch:$pre" \
        "$remote" "HEAD:refs/heads/$branch" >/dev/null 2>&1; then
        command git reset --quiet --hard "$pre" >/dev/null 2>&1
        printf 'result=push-refused\nhead=%s\noverlap=%s\n' "$pre" "$overlap"
        return 4
    fi
    printf 'result=rebased\nhead=%s\noverlap=%s\noverlap_files=%s\n' "$head" "$overlap" "$n"
}

# --- arm ---------------------------------------------------------------------
#
# Enable auto-merge, then READ IT BACK. Observed on GitLab (#1277): re-arming
# straight after a push printed nothing and left merge_when_pipeline_succeeds
# false until a second call — so the exit code of the arm call is not evidence.
# One re-arm on a false read-back, then armed=false and exit 1.

# The read-back goes through GraphQL, not `gh pr view --json`: gh exposes no
# merge-queue field at all, and asking for `isInMergeQueue` there fails with
# "Unknown JSON field" — so every GitHub arm read back as unreadable and
# reported armed=false while auto-merge WAS armed (measured live, gh 2.106,
# #1316). The offline stub answered the invented field, which hid it; it now
# rejects any field real gh does not list. Same owner/name resolution as
# cmd_native.
armed_github() {
    local slug
    slug="$(command gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)" || return 1
    case "$slug" in
        */*) ;;
        *) return 1 ;;
    esac
    # shellcheck disable=SC2016 # GraphQL variables, not shell expansions
    command gh api graphql \
        -f query='query($o:String!,$n:String!,$p:Int!){repository(owner:$o,name:$n){pullRequest(number:$p){state isInMergeQueue autoMergeRequest{enabledAt}}}}' \
        -f o="${slug%%/*}" -f n="${slug#*/}" -F p="$1" \
        --jq '.data.repository.pullRequest | if . == null then empty elif .state == "MERGED" then "merged" elif .isInMergeQueue then "queued" elif .autoMergeRequest != null then "armed" else "unarmed" end' \
        2>/dev/null
    # A null pullRequest (wrong number, wrong repo) projects to nothing: it is
    # an unread PR, so it must read back `unreadable`, never `unarmed`.
}

armed_gitlab() {
    local out
    out="$(command glab api "projects/:id/merge_requests/$1" 2>/dev/null)" || return 1
    # `unarmed` needs both fields read: a 200 with some other body (a proxy page)
    # is an unread MR, and `armed` would call it safe to push to. The state must
    # also be a known one: GitLab's `locked` is a merge in progress.
    case "$(json_field "$out" state):$(json_field "$out" merge_when_pipeline_succeeds)" in
        merged:*) printf 'merged' ;;
        ?*:true) printf 'armed' ;;
        opened:false | closed:false) printf 'unarmed' ;;
        *) return 1 ;;
    esac
}

# arm_refused — for cmd_arm, whose variables it reads and sets: an earlier arm can still
# be on, so read the state back and warn unless it is known to be off.
arm_refused() {
    read_back="$("armed_$platform" "$pr")" || read_back=""
    case "$read_back" in
        unarmed | merged) return 0 ;;
        armed | queued) armed=true ;;
    esac
    printf 'merge-queue: #%s may not be merged here, and its auto-merge is %s: disarm it now\n' "$pr" "${read_back:-unreadable}" >&2
}

cmd_arm() {
    local pr="" head="" base="" platform="" attempt=0 read_back policy flag rc=0 armed=false
    while [ $# -gt 0 ]; do
        case "$1" in
            --head)
                head="${2:-}"
                shift 2 || usage
                ;;
            --base)
                base="${2:-}"
                shift 2 || usage
                ;;
            --platform)
                platform="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                pr="$1"
                shift
                ;;
        esac
    done
    is_uint "$pr" || usage
    # --head is REQUIRED: an unpinned arm would let auto-merge land a commit CI
    # never judged (#1291). SHA-1 (40) or SHA-256 (64) object ids.
    case "$head" in
        '' | *[!0-9a-f]*) usage ;;
    esac
    [ "${#head}" -eq 40 ] || [ "${#head}" -eq 64 ] || usage
    case "$base" in '' | -*) usage ;; esac
    platform="$(resolve_platform "$platform")" || exit $?
    # An arm is a merge, so a path the repo reserves for a human stops it here (#1387),
    # before the forge is asked to merge: with the operator's own account it may say yes.
    # An earlier arm, of another head, can still be on, so each refusal says so.
    policy="$("${BASH:-bash}" "$SCRIPT_DIR/merge-policy.sh" check --head "$head" --base "$base")" || rc=$?
    case "$rc:$policy" in
        0:human_merge=false*) ;;
        *)
            arm_refused
            case "$rc:$policy" in
                1:human_merge=true*) ;;
                *) die "cannot tell whether a human must merge #$pr; this call did not arm it" ;;
            esac
            printf 'armed=%s\nread_back=human-merge-path\nstate=%s\nattempts=0\n%s\n' "$armed" "${read_back:-unreadable}" "$policy"
            return 1
            ;;
    esac
    # So is whether the merge may close an issue (#1911).
    rc=0
    policy="$("${BASH:-bash}" "$SCRIPT_DIR/closing-keywords.sh" check --head "$head" --base "$base" --pr "$pr" --platform "$platform")" || rc=$?
    if [ "$rc" -ne 0 ]; then
        arm_refused
        # Too late to refuse: it has merged, and the caller has that to clean up after.
        if [ "$read_back" = merged ]; then
            [ "$rc" -ne 1 ] || printf 'merge-queue: #%s has merged already, and may have closed an issue\n' "$pr" >&2
            printf 'armed=true\nmode=merged\nattempts=0\n%s\n' "$policy"
            return 0
        fi
        [ "$rc" -eq 1 ] || die "cannot tell whether merging #$pr closes an issue; this call did not arm it"
        printf 'armed=%s\nread_back=closing-keywords\nstate=%s\nattempts=0\n%s\n' "$armed" "${read_back:-unreadable}" "$policy"
        return 1
    fi
    # How to merge is the repo's choice too (#1386), and the script says why it refuses.
    policy="$("${BASH:-bash}" "$SCRIPT_DIR/delivery-policy.sh" merge-method --base "$base" --pr "$pr" --platform "$platform")" || {
        arm_refused
        die "cannot use the repo's merge method for #$pr; this call did not arm it"
    }
    flag="${policy#*flag=}"
    flag="${flag%%$'\n'*}"
    while [ "$attempt" -lt 2 ]; do
        attempt=$((attempt + 1))
        if [ "$platform" = github ]; then
            command gh pr merge "$pr" --auto "$flag" --match-head-commit "$head" >/dev/null 2>&1 || true
            read_back="$(armed_github "$pr")" || read_back=""
        else
            command glab mr merge "$pr" --auto-merge --yes ${flag:+"$flag"} --sha "$head" >/dev/null 2>&1 || true
            read_back="$(armed_gitlab "$pr")" || read_back=""
        fi
        case "$read_back" in
            merged | armed | queued)
                printf 'armed=true\nmode=%s\nattempts=%s\n' "$read_back" "$attempt"
                return 0
                ;;
        esac
    done
    printf 'armed=false\nread_back=%s\nattempts=%s\n' "${read_back:-unreadable}" "$attempt"
    return 1
}

# armed — the same read-back alone, asked before a push (#1603). Queue membership
# and auto-merge are separate GitHub states, and only this query sees both.
# Prints state=merged|queued|armed|unarmed. Only `unarmed` is exit 0; an answer
# that could not be read is exit 3, never `unarmed`. GitLab reports auto-merge
# only: merge-train membership is not in this answer (merge-step.md step 5).
cmd_armed() {
    local pr="" platform="" state
    while [ $# -gt 0 ]; do
        case "$1" in
            --platform)
                platform="${2:-}"
                shift 2 || usage
                ;;
            -*) usage ;;
            *)
                pr="$1"
                shift
                ;;
        esac
    done
    is_uint "$pr" || usage
    platform="$(resolve_platform "$platform")" || exit $?
    state="$("armed_$platform" "$pr")" || state=""
    case "$state" in
        unarmed) printf 'state=unarmed\n' ;;
        merged | queued | armed)
            printf 'state=%s\n' "$state"
            return 1
            ;;
        *) die "could not read whether #$pr is armed or queued" ;;
    esac
}

# --- dispatch ----------------------------------------------------------------

[ $# -ge 1 ] || usage
sub="$1"
shift
case "$sub" in
    classify) cmd_classify "$@" ;;
    native) cmd_native "$@" ;;
    acquire) cmd_acquire "$@" ;;
    release) cmd_release "$@" ;;
    status) cmd_status "$@" ;;
    rebase) cmd_rebase "$@" ;;
    arm) cmd_arm "$@" ;;
    armed) cmd_armed "$@" ;;
    -h | --help | help) usage ;;
    *) usage ;;
esac
