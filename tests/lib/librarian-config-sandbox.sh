# shellcheck shell=bash
# Shared plumbing for the librarian.toml loader fragments (#1833). Sourced by
# tests/validate-librarian-config.sh before tests/librarian-config/*.sh. A helper
# that one fragment uses stays in that fragment.
#
# The entry point defines LOADER, REAL_BASH and RUNTIMES before it sources this.

# shellcheck disable=SC2034  # SYS, REPO, OUT and ERR are read by the fragments

WORK="$(command mktemp -d)"
WORK="$(cd "$WORK" && command pwd -P)"
trap 'command chmod -R u+rwx "${WORK:?}" 2>/dev/null; command rm -rf "${WORK:?}"' EXIT

# fresh — a new empty home and empty repo; every case starts from one.
CASE_N=0
fresh() {
    CASE_N=$((CASE_N + 1))
    H="$WORK/$CASE_N/home"
    R="$WORK/$CASE_N/repo"
    command mkdir -p "$H/.claude" "$R/.git" "$R/sub/dir"
    SYS="$H/.claude/librarian.toml"
    REPO="$R/librarian.toml"
    CWD="$R"
    ENVS=("HOME=$H")
}

# toml FILE BODY — write a file with a valid schema_version and BODY after it.
toml() { command printf 'schema_version = 1\n%b' "$2" >"$1"; }

# load RUNTIME ARGS… — sets OUT, ERR and RC. The environment holds only PATH and
# ENVS: the caller may itself be a golem with GOLEM_* exported.
load() {
    local force=1
    [ "$1" = bash ] || force=0
    shift
    RC=0
    OUT="$(cd "$CWD" && command env -i "PATH=$PATH" "PATTERNS_FORCE_BASH=$force" "${ENVS[@]}" \
        "$REAL_BASH" "$LOADER" "$@" 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
}

# expect LABEL RC OUT ARGS… — the same answer from every runtime.
expect() {
    local label="$1" rc="$2" out="$3" rt
    shift 3
    for rt in $RUNTIMES; do
        load "$rt" "$@"
        assert_equals "$out" "$OUT" "$rt: $label: output"
        assert_exit "$rc" "$RC" "$rt: $label: exit code"
    done
}

# refuses LABEL TEXT [KEY] — exit 4, empty stdout, and TEXT on stderr.
refuses() {
    local rt
    for rt in $RUNTIMES; do
        load "$rt" get "${3:-golem.level}"
        assert_exit 4 "$RC" "$rt: $1: exit code"
        assert_equals "" "$OUT" "$rt: $1: prints no value"
        assert_contains "$ERR" "$2" "$rt: $1: says why"
    done
}

# as_another_user — put `id` and `python3` stubs on PATH that report another uid.
as_another_user() {
    local stub="$WORK/other-user" real
    if [ ! -d "$stub" ]; then
        command mkdir "$stub"
        command printf '#!/usr/bin/env sh\necho 99999\n' >"$stub/id"
        command chmod +x "$stub/id"
        if real="$(command -v python3)"; then
            command cat >"$stub/run.py" <<'EOF'
import os, runpy, sys
os.geteuid = lambda: 99999
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
EOF
            command printf '#!/usr/bin/env sh\n[ "$2" = -c ] && exec "%s" "$@"\nshift\nexec "%s" -I "%s" "$@"\n' \
                "$real" "$real" "$stub/run.py" >"$stub/python3"
            command chmod +x "$stub/python3"
        fi
    fi
    ENVS=("HOME=$H" "PATH=$stub:$PATH")
}

# bad LABEL TEXT BODY — BODY after a valid schema_version, in the repo file.
bad() {
    toml "$REPO" "$3"
    refuses "$1" "$2"
}
