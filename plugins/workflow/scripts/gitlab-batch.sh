# shellcheck shell=bash
# gitlab-batch — what merge-when-green.sh and wait-merged-batch.sh share (#1434).
# Sourced, not executed, after wait-loop.sh.
#
# wait-loop.sh owns the clock and the ceiling; this file adds a BATCH on top of
# it: entries read from a validated file, one state per entry, bounded `glab api`
# reads and page chains. Every parse is gitlab-batch.py's or gitlab-pipelines.py's.
#
# Output: wl_main captures the probe's stdout, so state lines go to fd 3, a
# duplicate of the caller's stdout: they appear as they happen, and survive a
# later exit 3. One line per CHANGE of an entry's state or detail. The counts
# line comes last on every way out, exit 3 included.
#
# A caller defines gb_label I (the leading `project=… …` pairs of entry I) and
# sets GB_STATES, the space-separated states it uses, `waiting` first.
#
# bash-3.2 clean, BSD-clean, coreutils via `command`. `glab` is called by name so
# a test can stub it on PATH.

GB_PY="$WL_DIR/gitlab-batch.py"
GP_PY="$WL_DIR/gitlab-pipelines.py"
GB_PAGE_SIZE="${LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE:-100}"
GB_MAX_PAGES="${LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES:-10}"
GB_FILE=""
GB_STATE=""
GB_N=0
GB_PROJ=()
GB_ENC=()
GB_MR=()
GB_SHA=()
GB_TIES=()
# A pipeline takes minutes; poll like ci-wait.sh does.
WL_INTERVAL="30"

# gb_flag FLAG VALUE — the flags both tools share; returns 1 for any other.
# shellcheck disable=SC2034  # the WL_* knobs are read by wait-loop.sh
gb_flag() {
    case "$1" in
        --file) GB_FILE="$2" ;;
        --level) WL_LEVEL="$2" ;;
        --elapsed-min) WL_CARRIED_MIN="$2" ;;
        --extensions-used) WL_EXT_USED="$2" ;;
        --interval) WL_INTERVAL="$2" ;;
        *) return 1 ;;
    esac
}

# gb_py / gp_py — the parsers, isolated (-I) so no file in the caller's cwd can
# shadow a stdlib import. Their own stderr passes through.
gb_py() { python3 -I "$GB_PY" "$@"; }
gp_py() { python3 -I "$GP_PY" "$@"; }

# gb_load KIND — check the knobs and runtime, then read GB_FILE into the GB_*
# arrays. All of it happens before any network call.
gb_load() {
    local v entries rc=0 a b c d
    [ -n "$GB_FILE" ] || wl_die_usage "needs --file FILE"
    [ -n "$WL_LEVEL" ] || wl_die_usage "needs --level L"
    for v in "$GB_PAGE_SIZE" "$GB_MAX_PAGES"; do
        wl_is_pos_int "$v" ||
            wl_die_usage "LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE / _MAX_PAGES must be positive integers, got '$v'"
    done
    # GitLab caps per_page at 100; a larger value would make every page look
    # short, and page 1 would read as the whole list.
    [ "$GB_PAGE_SIZE" -le 100 ] ||
        wl_die_usage "LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE must be 1-100, got '$GB_PAGE_SIZE'"
    wl_validate
    wl_python_reducer "$GB_PY"
    wl_python_reducer "$GP_PY"
    command -v glab >/dev/null 2>&1 || wl_die_tool "glab not found on PATH"

    entries="$(gb_py entries --kind "$1" "$GB_FILE")" || rc=$?
    [ "$rc" -ne 2 ] || wl_die_usage "refusing the batch file; nothing was contacted"
    [ "$rc" -eq 0 ] || wl_die_tool "could not read the batch file (exit $rc)"
    while read -r a b c d; do
        GB_PROJ+=("$a")
        GB_ENC+=("$b")
        if [ "$1" = mr ]; then
            GB_MR+=("$c")
            GB_SHA+=("$d")
        else
            GB_SHA+=("$c")
        fi
        GB_N=$((GB_N + 1))
    done <<EOT
$entries
EOT
}

# gb_run — start the loop. Never returns.
gb_run() {
    local i=0
    GB_STATE="$(command mktemp -d 2>/dev/null)" || wl_die_tool "mktemp failed"
    while [ "$i" -lt "$GB_N" ]; do
        command printf 'waiting\n' >"$GB_STATE/$i" || wl_die_tool "cannot write $GB_STATE"
        i=$((i + 1))
    done
    exec 3>&1
    wl_main
}

# gb_get ENDPOINT OUT [STATUS] — one bounded `glab api` read. With STATUS, an answer of
# that HTTP status is about this MR alone: it returns 1. Any other failure is exit 3 with
# glab's own words. fd 3 is closed for glab, so a stray descendant of it cannot
# hold the caller's pipe open.
gb_get() {
    local rc=0
    wl_bounded "$WL_PROBE_TIMEOUT" "$2" "$2.err" glab api "$1" 3>&- || rc=$?
    if [ "$rc" -ne 0 ]; then
        command printf '%s: glab api %s failed (exit %s):\n' "$WL_NAME" "$1" "$rc" >&2
        [ ! -s "$2.err" ] || command cat "$2.err" >&2
        [ -z "${3:-}" ] || ! command grep -qF "(HTTP $3)" "$2.err" || return 1
        exit 3
    fi
}

# gb_chain NAME ENDPOINT — read every page; prints the comma-joined page files.
# Whether the chain is COMPLETE is the parser's call (exit 3 at the cap).
gb_chain() {
    local n=1 f files="" rows sep="?"
    case "$2" in *'?'*) sep="&" ;; esac
    while :; do
        f="$WL_WORK/$1.$n.json"
        gb_get "$2${sep}per_page=$GB_PAGE_SIZE&page=$n" "$f"
        rows="$(gp_py rows --page-size "$GB_PAGE_SIZE" "$f")" || exit 3
        files="$files${files:+,}$f"
        [ "$(wl_val full "$rows" || true)" = 1 ] || break
        [ "$n" -lt "$GB_MAX_PAGES" ] || break
        n=$((n + 1))
    done
    command printf '%s' "$files"
}

# gb_ties I CHAIN — read the merged-results commits of entry I's MR pipelines
# until one that ran was built from its expected sha, as ci-wait-gitlab.sh does (#1699).
# Leaves the `--merge-commit COMMIT:FILE` arguments for `green` in GB_TIES. Which
# commit to read next, and when to stop, is gitlab-pipelines.py's call.
gb_ties() {
    local ans commit doc
    GB_TIES=()
    while :; do
        ans="$(gp_py merge-ref --mr "${GB_MR[$1]}" --sha "${GB_SHA[$1]}" --page-size "$GB_PAGE_SIZE" \
            --max-pages "$GB_MAX_PAGES" --chain "$2" ${GB_TIES[@]+"${GB_TIES[@]}"})" || exit 3
        commit="$(wl_val merge_sha "$ans")" || wl_die_tool "the parser printed no merge_sha"
        [ "$commit" != - ] || break
        # A commit never changes, so one read serves every poll. A failed read
        # exits, so a partial file is never reused.
        doc="$WL_WORK/commit.$1.$commit.json"
        [ -e "$doc" ] || gb_get "projects/${GB_ENC[$1]}/repository/commits/$commit" "$doc"
        GB_TIES+=(--merge-commit "$commit:$doc")
    done
}

# gb_default_branch I — the project's default branch, url-encoded; read once.
gb_default_branch() {
    local doc="$WL_WORK/project.$1.json" ans
    if [ ! -s "$GB_STATE/branch.$1" ]; then
        gb_get "projects/${GB_ENC[$1]}" "$doc"
        ans="$(gb_py project "$doc")" || exit 3
        wl_val branch "$ans" >"$GB_STATE/branch.$1" || wl_die_tool "the parser printed no branch"
    fi
    command cat "$GB_STATE/branch.$1"
}

# gb_state I — the entry's state word.
gb_state() {
    local s _
    read -r s _ <"$GB_STATE/$1" || wl_die_tool "lost the state of entry $1"
    command printf '%s' "$s"
}

# gb_set I STATE [PAIRS] — record a state; print one line if anything changed.
gb_set() {
    local new="$2${3:+ $3}" old=""
    IFS= read -r old <"$GB_STATE/$1" || true
    [ "$new" != "$old" ] || return 0
    command printf '%s state=%s\n' "$(gb_label "$1")" "$new" >&3
    command printf '%s\n' "$new" >"$GB_STATE/$1" || wl_die_tool "cannot write $GB_STATE"
}

# gb_count STATE — how many entries are in STATE.
gb_count() {
    local i=0 n=0 s
    while [ "$i" -lt "$GB_N" ]; do
        s="$(gb_state "$i")" || exit 3
        [ "$s" != "$1" ] || n=$((n + 1))
        i=$((i + 1))
    done
    command printf '%s' "$n"
}

# gb_counts — `total=N waiting=N <state>=N …`, dashes as underscores.
gb_counts() {
    local s
    command printf 'total=%s' "$GB_N"
    for s in $GB_STATES; do
        command printf ' %s=%s' "${s//-/_}" "$(gb_count "$s")"
    done
}

# gb_result GOOD — the probe's answer: pending while any entry waits, pass when
# every entry is in state GOOD, else fail.
gb_result() {
    local result=fail waiting good
    waiting="$(gb_count waiting)" || exit 3
    good="$(gb_count "$1")" || exit 3
    if [ "$waiting" != 0 ]; then
        result=pending
    elif [ "$good" = "$GB_N" ]; then
        result=pass
    fi
    command printf 'result=%s\ndetail=%s\n' "$result" "$(gb_counts)"
}

# The last line on every way out of the loop.
wl_on_exit() {
    [ -n "$GB_STATE" ] || return 0
    command printf 'summary=batch %s\n' "$(gb_counts)"
    command rm -rf "$GB_STATE"
}
