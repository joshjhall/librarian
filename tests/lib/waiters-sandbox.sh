# shellcheck shell=bash
# waiters-sandbox.sh — shared plumbing for tests/validate-waiters.sh (#1433).
# Sourced by the entry point, never executed.
#
# ONE PATH stub answers for every CLI a waiter calls (gh, glab, docker, incus,
# curl). It serves RAW output — the text, the stderr, the exit code the real CLI
# would give — so every case runs through the waiter's own parsing; a stub that
# pre-reduced the answer would leave the reduction untested (#1245).
#
# Fixtures are keyed on the WHOLE argv: `<cli> <arg> <arg>…`, every non-alnum
# byte mapped to `_` (wf_key). For one key the stub serves, in order:
#   <key>.hang   never answers (sleeps 5 s — past the waiter's probe bound)
#   <key>.err    text copied to stderr
#   <key>.N      the Nth call's stdout when present (a state that moves), else
#   <key>        stdout
#   <key>.rc     exit code (default 0)
# A call with no fixture exits 1 AND is logged to $WF_FX/unexpected; run_waiter
# turns that into RC=99, so an unexpected call can never be what makes an
# exit-3 case pass. Every call is logged to $WF_FX/calls.
#
# gh JSON fixtures are checked against tests/lib/gh-api-fields.tsv through
# tests/lib/gh-fields.sh (`gh_field_check FIELDS SRC` prints the invented keys):
# a stub serving a field real GitHub never returns lets code read it and pass
# offline (#1316). A refusal is logged to $WF_FX/unexpected too. glab fixtures get
# the same check from tests/lib/glab-fields.sh, keyed on the endpoint, so a
# `glab api` call must put the endpoint right after `api`.
#
# bash-3.2 clean; coreutils via `command`.

WF_SB="$(command mktemp -d)"
trap 'command rm -rf "$WF_SB"' EXIT
WF_STUB_BIN="$WF_SB/bin"
command mkdir -p "$WF_STUB_BIN"
export WF_GH_FIELDS="$WF_LIB_DIR/gh-api-fields.tsv"
export WF_GH_FIELDS_LIB="$WF_LIB_DIR/gh-fields.sh"
export WF_GLAB_FIELDS="$WF_LIB_DIR/glab-api-fields.tsv"
export WF_GLAB_FIELDS_LIB="$WF_LIB_DIR/glab-fields.sh"
# A caller's own tuning must not move the ceilings and page sizes cases rely on.
unset LIBRARIAN_CI_WAIT_TIMEOUT LIBRARIAN_CI_WAIT_MAX_EXTENSIONS \
    LIBRARIAN_WAIT_GH_PAGE_SIZE LIBRARIAN_WAIT_GH_MAX_PAGES \
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES \
    LIBRARIAN_MERGE_TIMEOUT
# The scripts under test. The mutation fragment points this at a mutated copy.
WAITERS="$WF_SCRIPTS"

command cat >"$WF_STUB_BIN/_stub" <<'STUB'
#!/usr/bin/env bash
fx="${WF_FX:?}"
cli="$(basename "$0")"
line="$cli"
for a in "$@"; do line="$line $a"; done
printf '%s\n' "$line" >>"$fx/calls"
key="$(printf '%s' "$line" | tr -c 'A-Za-z0-9' '_')"
n="$(grep -cxF "$line" "$fx/calls")"
[ -e "$fx/$key.hang" ] && exec sleep 5
[ -e "$fx/$key.err" ] && cat "$fx/$key.err" >&2
# gh >= 2.106 hints on stderr even on success; no parse may read it (#1302).
[ "$cli" != gh ] || printf 'hint: use this instead of polling:\n    gh event listen --resource x\n' >&2
src="$fx/$key"
[ -e "$fx/$key.$n" ] && src="$fx/$key.$n"
if [ ! -e "$src" ] && [ ! -e "$fx/$key.rc" ]; then
    printf 'no fixture: %s\n' "$line" >>"$fx/unexpected"
    echo "stub: no fixture for: $line" >&2
    exit 1
fi
if [ "$cli" = gh ] && [ -e "$src" ]; then
    if [ ! -r "${WF_GH_FIELDS_LIB:-}" ]; then
        printf 'field check unavailable: %s\n' "$line" >>"$fx/unexpected"
        exit 70
    fi
    # shellcheck source=tests/lib/gh-fields.sh
    . "$WF_GH_FIELDS_LIB"
    bad="$(gh_field_check "${WF_GH_FIELDS:?}" "$src")" || {
        printf 'field check crashed: %s\n' "$line" >>"$fx/unexpected"
        exit 70
    }
    if [ -n "$bad" ]; then
        printf 'invented field(s) %s: %s\n' "$bad" "$line" >>"$fx/unexpected"
        echo "stub: field(s) '$bad' not returned by real GitHub (tests/lib/gh-api-fields.tsv)" >&2
        exit 1
    fi
fi
if [ "$cli" = glab ] && [ -e "$src" ]; then
    if [ ! -r "${WF_GLAB_FIELDS_LIB:-}" ]; then
        printf 'field check unavailable: %s\n' "$line" >>"$fx/unexpected"
        exit 70
    fi
    # shellcheck source=tests/lib/glab-fields.sh
    . "$WF_GLAB_FIELDS_LIB"
    bad="$(glab_field_check "${WF_GLAB_FIELDS:?}" "$(glab_field_kind "${2:-}")" "$src")" || {
        printf 'field check crashed: %s\n' "$line" >>"$fx/unexpected"
        exit 70
    }
    if [ -n "$bad" ]; then
        printf 'invented field(s) %s: %s\n' "$bad" "$line" >>"$fx/unexpected"
        echo "stub: field(s) '$bad' not returned by real GitLab (tests/lib/glab-api-fields.tsv)" >&2
        exit 1
    fi
fi
[ ! -e "$src" ] || cat "$src"
[ -e "$fx/$key.rc" ] && exit "$(cat "$fx/$key.rc")"
exit 0
STUB
command chmod +x "$WF_STUB_BIN/_stub"
for _wf_cli in gh glab docker incus curl; do
    command ln -s _stub "$WF_STUB_BIN/$_wf_cli"
done
unset _wf_cli

# A `date +%s` that advances one second per CALL. With WF_FAST_CLOCK=1 a
# still-pending waiter reaches its real 1 s ceiling on the first poll instead of
# sleeping to it: for the cases that expect 9 and the mutation replays. The real
# clock is pinned in 10-loop.sh; bounded_run reads none, so probe bounds stay
# real.
WF_CLOCK_BIN="$WF_SB/clock-bin"
command mkdir -p "$WF_CLOCK_BIN"
command cat >"$WF_CLOCK_BIN/date" <<'CLOCK'
#!/usr/bin/env bash
[ "$*" = "+%s" ] || { echo "clock stub: only +%s, got: $*" >&2; exit 64; }
t="$(cat "${WF_FX:?}/clock" 2>/dev/null || echo 1000)"
echo $((t + 1)) >"$WF_FX/clock"
echo "$t"
CLOCK
command chmod +x "$WF_CLOCK_BIN/date"

# wf_path_without CLI… — print a PATH dir holding only what the waiters need,
# minus each CLI, for the "not installed" cases (use as WF_PATH). Wrappers, not
# symlinks: a python3 shim may resolve itself by its own location.
wf_path_without() {
    local dir="$WF_FX/path" t real
    command mkdir -p "$dir"
    for t in bash env dirname basename grep mktemp rm cat date sleep tr wc git python3 gh docker glab; do
        case " $* " in *" $t "*) continue ;; esac
        case "$t" in
            gh | docker | glab) real="$WF_STUB_BIN/$t" ;;
            *) real="$(type -P "$t")" ;;
        esac
        command printf '#!%s\nexec "%s" "$@"\n' "$(type -P bash)" "$real" >"$dir/$t"
        command chmod +x "$dir/$t"
    done
    command printf '%s' "$dir"
}

wf_key() { command printf '%s' "$1" | command tr -c 'A-Za-z0-9' '_'; }

# new_case — a fresh fixture dir for one case.
new_case() {
    WF_FX="$WF_SB/fx.$RANDOM$RANDOM"
    command mkdir -p "$WF_FX"
    : >"$WF_FX/calls"
}

# wfx "CLI ARG…" CONTENT [SUFFIX] — the raw answer for one exact argv. SUFFIX is
# `.rc`, `.err`, `.hang` or `.N` (see header).
wfx() { command printf '%s' "$2" >"$WF_FX/$(wf_key "$1")${3:-}"; }

# run_waiter SCRIPT ARGS… — run $WAITERS/SCRIPT against the current fixtures;
# sets OUT, ERR, RC. The probe bound is 15 s so a loaded box never reads a slow
# stub as a hang; a .hang case sets PROBE=1 (2 for wait-http) and costs that.
run_waiter() {
    local script="$1"
    shift
    RC=0
    local path="$WF_STUB_BIN:$PATH"
    [ "${WF_FAST_CLOCK:-0}" = 0 ] || path="$WF_CLOCK_BIN:$path"
    [ -z "${WF_PATH:-}" ] || path="$WF_PATH"
    OUT="$(PATH="$path" WF_FX="$WF_FX" \
        LIBRARIAN_WAIT_PROBE_TIMEOUT="${PROBE:-15}" \
        LIBRARIAN_CI_WAIT_POLL_TIMEOUT="${PROBE:-15}" \
        bash "$WAITERS/$script" "$@" 2>"$WF_FX/stderr")" || RC=$?
    ERR="$(command cat "$WF_FX/stderr")"
    if [ -s "$WF_FX/unexpected" ]; then
        ERR="$ERR
UNEXPECTED STUB CALLS:
$(command cat "$WF_FX/unexpected")"
        # shellcheck disable=SC2034  # read by the sourced fragments
        RC=99
    fi
}

# val KEY — the value of a `key=value` line in $OUT.
val() {
    local line
    while IFS= read -r line; do
        case "$line" in "$1="*)
            command printf '%s' "${line#"$1"=}"
            return 0
            ;;
        esac
    done <<VAL
$OUT
VAL
    return 1
}
