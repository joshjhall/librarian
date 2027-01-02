#!/usr/bin/env bash
# librarian-setup.sh: detect, recommend and write librarian.toml (#1385).
#
# The rules are unit-tested in tests/python/test_librarian_setup.py and test_setup_*.py.
# This suite runs the real wrapper from an empty host and repo, against a stub gh that
# records every call, and has both runtimes of the config loader read what was written.
#
# bash-3.2 clean; no network.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
SETUP="$SCRIPTS/librarian-setup.sh"

if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    echo "validate-librarian-setup: needs python3 >= 3.11 (skipping)"
    exit 77
fi

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "librarian-setup.sh, the script behind /workflow:setup (#1385)"

WORK="$(command mktemp -d "${TMPDIR:-/tmp}/validate-setup.XXXXXX")"
WORK="$(cd "$WORK" && command pwd -P)"
trap 'command rm -rf "${WORK:?}"' EXIT

REAL_BASH="$(command -v bash)"
STUBS="$WORK/stubs"
CALLS="$WORK/gh-calls"
command mkdir "$STUBS"
command cat >"$STUBS/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$GH_CALLS"
[ -z "${GH_DOWN:-}" ] || { echo "HTTP 503" >&2; exit 1; }
case "${!#}" in
    query=query*mergeQueue*) echo '{"data":{"repository":{"mergeQueue":null}}}' ;;
    */rules/branches/trunk) echo '[]' ;;
    */branches/trunk) echo '{"protected": false}' ;;
    'repos/{owner}/{repo}') echo '{"default_branch": "trunk", "allow_squash_merge": false,
        "allow_merge_commit": true, "allow_rebase_merge": true}' ;;
    *) echo "HTTP 404" >&2; exit 1 ;;
esac
STUB
command chmod +x "$STUBS/gh"

# fresh — a new empty home, and a repo with a GitHub remote, CI and no config.
CASE_N=0
fresh() {
    CASE_N=$((CASE_N + 1))
    H="$WORK/$CASE_N/home"
    R="$WORK/$CASE_N/repo"
    command mkdir -p "$H" "$R/.github/workflows"
    command touch "$R/.github/workflows/ci.yml"
    in_repo git init -q
    in_repo git remote add origin https://github.com/o/r.git
    SYS="$H/.claude/librarian.toml"
    REPO="$R/librarian.toml"
    : >"$CALLS"
}

# in_repo CMD… — run in the repo with only these variables set.
in_repo() {
    (cd "$R" && command env -i "PATH=$STUBS:$PATH" "HOME=$H" "GH_CALLS=$CALLS" \
        GIT_CONFIG_NOSYSTEM=1 ${EXTRA[@]+"${EXTRA[@]}"} "$@")
}
EXTRA=()

# setup ARGS… — sets OUT, ERR and RC.
setup() {
    RC=0
    OUT="$(in_repo "$REAL_BASH" "$SETUP" "$@" 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
}

field() { command printf '%s\n' "$OUT" | command sed -n "s/^$1=//p"; }

# write FLAGS… — plan, then apply with the digest it printed.
write() {
    setup plan "$@"
    assert_exit 0 "$RC" "plan: $ERR"
    setup apply "$@" --digest "$(field digest)"
    assert_exit 0 "$RC" "apply: $ERR"
}

# accept_all — turn every recommendation of `detect` into FLAGS.
accept_all() {
    setup detect --set identity.golem=operator
    assert_exit 0 "$RC" "detect: $ERR"
    command printf '%s' "$OUT" | python3 -c '
import json, sys
for q in json.load(sys.stdin)["questions"]:
    assert q["reason"], q
    value = q["recommended"] if q["recommended"] is not None else q["current"]
    if value is not None:
        print(q["key"] + "=" + (value if isinstance(value, str) else json.dumps(value)))
' >"$WORK/answers" || assert_true false "a question has no reason"
    FLAGS=()
    local line
    while IFS= read -r line; do FLAGS+=(--set "$line"); done <"$WORK/answers"
}

# reads KEY WANT — both runtimes of the loader read WANT.
reads() {
    local force got
    for force in 0 1; do
        got="$(in_repo env "PATTERNS_FORCE_BASH=$force" "$REAL_BASH" \
            "$SCRIPTS/librarian-config.sh" get "$1" 2>&1)" || true
        assert_equals "$2" "$got" "force_bash=$force reads $1"
    done
}

# only_reads — gh was called, and each call was `gh api [--paginate] PATH`, or the one
# GraphQL query for a merge queue.
only_reads() {
    assert_true "[ -s '$CALLS' ]" "gh was called"
    local odd
    odd="$(command grep -Ev '^api ((--paginate )?repos/[^ ]*|graphql -F o=\{owner\} -F n=\{repo\} -f b=[^ ]+ -f query=query\([^ ]*\)\{repository\([^ ]*)$' "$CALLS" || true)"
    assert_equals "" "$odd" "every gh call is a plain read"
}

test_fresh_host_and_repo() {
    fresh
    accept_all
    write "${FLAGS[@]}"
    assert_file_exists "$SYS" "system-level file"
    assert_file_exists "$REPO" "repo-level file"
    reads golem.level 3
    reads branch.base_ref origin/trunk
    reads commit.default_branch pr-only
    reads merge.method merge
    reads identity.golem operator
    reads review.human_merge_paths /.github/workflows/
    reads review.expected_rules required-checks
    setup forge-commands --check ci
    assert_contains "$OUT" "--method POST" "the command is printed"
    only_reads
}

test_rerun_changes_nothing() {
    fresh
    accept_all
    write "${FLAGS[@]}"
    command cp "$SYS" "$WORK/sys.before"
    command cp "$REPO" "$WORK/repo.before"
    accept_all
    write "${FLAGS[@]}"
    assert_equals "nothing" "$(field wrote)" "the same answers write nothing"
    write
    assert_equals "nothing" "$(field wrote)" "no answers write nothing"
    assert_true "cmp -s '$SYS' '$WORK/sys.before'" "system-level file is identical"
    assert_true "cmp -s '$REPO' '$WORK/repo.before'" "repo-level file is identical"
}

test_everything_declined() {
    fresh
    write
    assert_equals "schema_version = 1" "$(command cat "$SYS")" "system-level file"
    assert_equals "schema_version = 1" "$(command cat "$REPO")" "repo-level file"
    reads golem.level 4
}

test_reading_commands_write_nothing() {
    fresh
    setup detect
    setup plan --set golem.level=3
    assert_contains "$OUT" "+level = 3" "plan shows the diff"
    setup apply --set golem.level=3 --digest 0000000000000000
    assert_exit 1 "$RC" "a wrong digest"
    setup apply --set golem.level=3
    assert_exit 2 "$RC" "no digest"
    setup plan --set golem.level=9
    assert_exit 2 "$RC" "a value that is not allowed"
    assert_contains "$ERR" "golem.level" "names the key"
    setup plan --unset no.such
    assert_exit 2 "$RC" "a key that does not exist"
    assert_true "[ ! -e '$SYS' ]" "no system-level file"
    assert_true "[ ! -e '$REPO' ]" "no repo-level file"
}

test_an_unusable_file_is_left_alone() {
    fresh
    command printf 'level = [\n' >"$REPO"
    setup plan --set merge.method=merge
    assert_exit 4 "$RC" "malformed TOML"
    assert_contains "$ERR" "$REPO" "names the file"
    assert_equals "level = [" "$(command cat "$REPO")" "the file is unchanged"
    assert_true "[ ! -e '$SYS' ]" "the other file is not written either"
}

test_a_silent_forge() {
    fresh
    EXTRA=(GH_DOWN=1)
    setup detect
    assert_exit 0 "$RC" "detect still answers"
    assert_contains "$OUT" "HTTP 503" "and says why a fact is unknown"
    write --set commit.default_branch=pr-only
    setup forge-commands
    assert_exit 3 "$RC" "forge-commands cannot tell"
    assert_equals "" "$OUT" "and prints no command"
    EXTRA=()
}

test_no_python() {
    fresh
    local old="$WORK/old-python"
    command mkdir -p "$old"
    command printf '#!/usr/bin/env sh\nexit 1\n' >"$old/python3"
    command chmod +x "$old/python3"
    EXTRA=("PATH=$old:$PATH")
    setup detect
    EXTRA=()
    assert_exit 3 "$RC" "python older than 3.11"
    assert_contains "$ERR" "python3 >= 3.11" "says what is missing"
}

run_test test_fresh_host_and_repo "a fresh host and repo get both files, and the forge is only read"
run_test test_rerun_changes_nothing "a re-run with the same answers is a no-op"
run_test test_everything_declined "every recommendation can be declined"
run_test test_reading_commands_write_nothing "detect, plan and a wrong digest write nothing"
run_test test_an_unusable_file_is_left_alone "an unusable file is left alone"
run_test test_a_silent_forge "a forge that does not answer"
run_test test_no_python "no usable python"

generate_report
