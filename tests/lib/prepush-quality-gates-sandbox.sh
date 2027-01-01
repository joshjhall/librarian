# shellcheck shell=bash
# Shared sandbox for the pre-push wrapper's test fragments (#1707, extracted from
# tests/validate-prepush-quality-gates.sh). Sourced, not executed.
#
# Sourced by that entry point BEFORE its fragments under
# tests/prepush-quality-gates/. It builds the one fixture repo that every case
# shares and changes, so the entry point's dispatch order matters. Only helpers
# that two or more fragments use live here. WRAPPER, GUARD and REPO_ROOT come
# from the entry point.

# shellcheck disable=SC2034  # C*/ZERO40/HOLDER/HOOK_* are read by the fragments

REAL_BASH="$(command -v bash)"

# Git's hook-exported environment, scrubbed so a pre-push run stays hermetic.
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# This suite runs inside a pre-push that already holds one of the host's slots, so
# it must not wait for another (#1604). validate-prepush-slots.sh covers them.
export LIBRARIAN_PREPUSH_SLOTS=0

ZERO40="0000000000000000000000000000000000000000"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/prepush-wrapper-test.XXXXXX")"
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; command rm -rf "$SANDBOX"' EXIT

R="$SANDBOX/repo"
g() {
    env "${GIT_SCRUB[@]/#/-u}" git -C "${R:?}" -c user.name=t -c user.email=t@example.invalid \
        -c commit.gpgsign=false "$@"
}

# Repo shape:  main: c1 (a.txt) --- c2 (b.txt)         <- origin/main
#              feature (from c1):  c3 (plugins/x.sh) --- c4 (tests/y.sh)
command mkdir -p "$R/bin" "$R/tests/lib"
env "${GIT_SCRUB[@]/#/-u}" git init -q -b main "$R" 2>/dev/null ||
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$R"
g checkout -q -B main
command cp "$WRAPPER" "$GUARD" "$REPO_ROOT/bin/prepush-record.sh" "$REPO_ROOT/bin/bounded-run.sh" \
    "$REPO_ROOT/bin/prepush-slots.sh" "$R/bin/"
command cp "$REPO_ROOT/tests/lib/narrow.sh" "$R/tests/lib/"
echo a >"$R/a.txt"
g add -A && g commit -qm c1
C1="$(g rev-parse HEAD)"
echo b >"$R/b.txt"
g add -A && g commit -qm c2
C2="$(g rev-parse HEAD)"
g update-ref refs/remotes/origin/main "$C2"
g checkout -q -b feature "$C1"
command mkdir -p "$R/plugins" "$R/tests"
echo x >"$R/plugins/x.sh"
g add -A && g commit -qm c3
C3="$(g rev-parse HEAD)"
echo y >"$R/tests/y.sh"
g add -A && g commit -qm c4
C4="$(g rev-parse HEAD)"

STUB="$SANDBOX/run-all-stub.sh"
cat >"$STUB" <<'STUB_EOF'
#!/usr/bin/env bash
printf 'ARGS:'
printf ' %s' "$@"
printf '\n'
prev=""
for a in "$@"; do
    if [ "$prev" = "--changed-files" ]; then
        printf 'LIST:\n'
        cat "$a"
    fi
    prev="$a"
done
exit 0
STUB_EOF

# wrap <stdin text> [VAR=value...] — run the sandboxed wrapper with the stub.
wrap() {
    local input="$1"
    shift
    command printf '%s' "$input" |
        env "${GIT_SCRUB[@]/#/-u}" -uLIBRARIAN_PREPUSH_FULL -uLIBRARIAN_PREPUSH_SERIAL \
            -uPREPUSH_BASE_REF PREPUSH_RUN_ALL="$STUB" "$@" "$REAL_BASH" "$R/bin/prepush-quality-gates.sh" 2>&1
}

assert_full_run() { # <output> <reason-substring> <message>
    assert_contains "$1" "quality-gates: FULL SUITE — $2" "$3: falls back to the full suite, naming why"
    assert_contains "$1" "ARGS: --parallel" "$3: the runner still runs (in parallel)"
    assert_not_contains "$1" "--changed-files" "$3: nothing is narrowed"
}

# hook_run <remote arg> <stub> <stdin> [VAR=value...] — the hook as lefthook
# calls it; sets HOOK_OUT / HOOK_RC. The caller's own LIBRARIAN_PREPUSH_* must
# not reach it: this suite runs INSIDE a push that may set them.
hook_run() {
    local remote="$1" stub="$2" input="$3"
    shift 3
    HOOK_RC=0
    HOOK_OUT="$(command printf '%s' "$input" |
        env "${GIT_SCRUB[@]/#/-u}" -uLIBRARIAN_PREPUSH_FULL -uLIBRARIAN_PREPUSH_SERIAL \
            -uLIBRARIAN_PREPUSH_RECORD -uLIBRARIAN_TEST_TIER -uPREPUSH_BASE_REF PREPUSH_RUN_ALL="$stub" "$@" \
            "$REAL_BASH" "$R/bin/prepush-quality-gates.sh" "$remote" 2>&1)" || HOOK_RC=$?
}
