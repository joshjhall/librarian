#!/usr/bin/env bash
# Coverage for bin/handoff-r.sh and the rows it keeps (issue #1662).
#
# The property that matters is the merge: two branches that each record a
# handoff must merge without a conflict. The control case runs the OLD layout
# (both branches append to one table) through the same merge and requires a
# conflict, so a fixture that could never conflict cannot pass for a fix.
#
# Pure bash + coreutils via the `command` builtin; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HANDOFF_R="$REPO_ROOT/bin/handoff-r.sh"
REAL_BASH="$(command -v bash)"
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_OBJECT_DIRECTORY GIT_PREFIX GIT_CEILING_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "handoff-r.sh one-file-per-handoff rows (#1662)"

WORK="$(command mktemp -d)"
trap 'command rm -rf "$WORK"' EXIT
TAB="$(command printf '\t')"

jq_missing() { ! command -v jq >/dev/null 2>&1; }

# g <repo> <git args...> — git with no inherited repo state, config or hooks.
g() {
    local repo="$1"
    shift
    command env "${GIT_SCRUB[@]/#/-u}" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
        git -C "${repo:?}" -c user.name=t -c user.email=t@example.invalid \
        -c commit.gpgsign=false "$@"
}

# state <file> <issue> <marker-json>
state() {
    command printf '{"issue":%s,"checkpoint":{"handoff_marker":%s}}\n' "$2" "$3" >"$1"
}

# run <rows-dir> <args...> — sets RUN_OUT (stdout + stderr) / RUN_RC.
run() {
    local dir="$1"
    shift
    RUN_RC=0
    RUN_OUT="$(HANDOFF_R_DIR="$dir" "$REAL_BASH" "$HANDOFF_R" "$@" 2>&1)" || RUN_RC=$?
}

# new_repo <path> — one commit holding one recorded row and one old-style table.
new_repo() {
    command mkdir -p "$1/rows"
    g "$1" init -q
    g "$1" checkout -q -b main
    command printf '2026-01-01\t1\t180000\t102\t3\tbase\n' >"$1/rows/1-2026-01-01-01.tsv"
    command printf '| base |\n' >"$1/table.md"
    g "$1" add -A
    g "$1" commit -q -m base
}

test_two_branches_merge_clean() {
    jq_missing && {
        skip_test "jq absent"
        return 0
    }
    local repo="$WORK/merge" changed rc=0
    new_repo "$repo"
    # The SAME issue on both branches: the timestamp alone must separate them.
    state "$WORK/a.json" 7 '{"context_tokens":181000,"pct_of_threshold":103,"at":"2026-01-02T10:00:00Z","r_measured":3,"r_measured_note":"from a"}'
    state "$WORK/b.json" 7 '{"context_tokens":182000,"pct_of_threshold":104,"at":"2026-01-02T10:00:01Z","r_measured":4,"r_measured_note":"from b"}'
    local b
    for b in a b; do
        g "$repo" checkout -q -b "$b" main
        run "$repo/rows" record "$WORK/$b.json"
        assert_exit 0 "$RUN_RC" "branch $b records its row"
        g "$repo" add -A
        g "$repo" commit -q -m "$b"
        changed="$(g "$repo" diff --name-status main "$b")"
        assert_equals "1" "$(command printf '%s\n' "$changed" | command grep -c .)" "branch $b changes one path"
        assert_equals "A" "${changed%%"$TAB"*}" "branch $b only adds a file"
    done
    g "$repo" checkout -q main
    g "$repo" merge -q --no-edit a >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "the first branch merges"
    g "$repo" merge -q --no-edit b >/dev/null 2>&1 || rc=$?
    assert_exit 0 "$rc" "the second branch merges without a conflict"
    run "$repo/rows" print
    assert_contains "$RUN_OUT" "from a" "branch a's row survives the merges"
    assert_contains "$RUN_OUT" "from b" "branch b's row survives the merges"
}

test_shared_table_control_conflicts() {
    local repo="$WORK/control" b rc=0
    new_repo "$repo"
    for b in a b; do
        g "$repo" checkout -q -b "$b" main
        command printf '| from %s |\n' "$b" >>"$repo/table.md"
        g "$repo" commit -q -am "$b"
    done
    g "$repo" checkout -q main
    g "$repo" merge -q --no-edit a >/dev/null 2>&1
    g "$repo" merge -q --no-edit b >/dev/null 2>&1 || rc=$?
    assert_exit 1 "$rc" "appending to one shared table conflicts"
    assert_equals "table.md" "$(g "$repo" diff --name-only --diff-filter=U)" "the table is the conflicting file"
}

test_record_writes_the_marker_values() {
    jq_missing && {
        skip_test "jq absent"
        return 0
    }
    local dir="$WORK/values"
    state "$WORK/v.json" 9 '{"context_tokens":181000,"pct_of_threshold":103,"at":"2026-01-02T10:00:00Z","r_measured":0,"r_measured_note":" a\tb\n c\u001b\u0007 | d "}'
    run "$dir" record "$WORK/v.json"
    assert_equals "$dir/9-2026-01-02T100000Z.tsv" "$RUN_OUT" "prints the file it created"
    assert_equals "2026-01-02${TAB}9${TAB}181000${TAB}103${TAB}0${TAB}a b c / d" \
        "$(command cat "$dir/9-2026-01-02T100000Z.tsv")" "R=0 is kept and the note cannot break the row"

    state "$WORK/v.json" 9 '{"at":"2026-01-03T10:00:00Z","r_measured":null}'
    run "$dir" record "$WORK/v.json"
    assert_equals "2026-01-03${TAB}9${TAB}—${TAB}—${TAB}null${TAB}—" \
        "$(command cat "$dir/9-2026-01-03T100000Z.tsv")" "a lost count is null and missing readings are a dash"
}

test_record_refuses() {
    jq_missing && {
        skip_test "jq absent"
        return 0
    }
    local dir="$WORK/refuse" m
    state "$WORK/r.json" 9 '{"at":"2026-01-02T10:00:00Z","r_measured":3}'
    run "$dir" record "$WORK/r.json"
    state "$WORK/r.json" 9 '{"at":"2026-01-02T10:00:00Z","r_measured":8}'
    run "$dir" record "$WORK/r.json"
    assert_exit 1 "$RUN_RC" "the same handoff cannot be recorded twice"
    assert_contains "$RUN_OUT" "already recorded" "the error says why"
    assert_contains "$(command cat "$dir"/*.tsv)" "${TAB}3${TAB}" "the first row is untouched"

    for m in null '"yes"'; do
        state "$WORK/r.json" 9 "$m"
        run "$dir" record "$WORK/r.json"
        assert_exit 1 "$RUN_RC" "marker $m is refused"
        assert_contains "$RUN_OUT" "no handoff_marker" "marker $m is refused for its type"
    done
    # The reason is asserted too: a bad path would also fail later, at the create.
    # The last two are valid ISO times whose names would sort out of time order.
    for m in '' '../../x' '2026-01-02T10:00:00Z/../x' '2026-01-02T10:00:00.5Z' '2026-01-02T10:00:00+0200'; do
        state "$WORK/r.json" 9 "{\"at\":\"$m\",\"r_measured\":3}"
        run "$dir" record "$WORK/r.json"
        assert_exit 1 "$RUN_RC" "timestamp '$m' is refused"
        assert_contains "$RUN_OUT" "at is not UTC" "timestamp '$m' is refused by the guard"
    done
    state "$WORK/r.json" 9 '{"r_measured":3}'
    run "$dir" record "$WORK/r.json"
    assert_contains "$RUN_OUT" "at is not UTC" "a marker with no timestamp is refused"
    for m in '"r_measured":""' '"r_measured":"3\t4"' '"context_tokens":"x|y"' '"pct_of_threshold":""'; do
        state "$WORK/r.json" 9 "{\"at\":\"2026-01-04T10:00:00Z\",$m}"
        run "$dir" record "$WORK/r.json"
        assert_exit 1 "$RUN_RC" "non-numeric reading $m is refused"
    done
    for m in '"../x"' null; do
        state "$WORK/r.json" "$m" '{"at":"2026-01-04T10:00:00Z","r_measured":3}'
        run "$dir" record "$WORK/r.json"
        assert_exit 1 "$RUN_RC" "issue $m is refused"
    done
    : >"$WORK/empty.json"
    run "$dir" record "$WORK/empty.json"
    assert_exit 1 "$RUN_RC" "an empty state file is refused"
    state "$WORK/r.json" 9 '{"at":"2026-01-04T10:00:00Z","r_measured":3}'
    command cat "$WORK/r.json" "$WORK/r.json" >"$WORK/two.json"
    run "$dir" record "$WORK/two.json"
    assert_exit 1 "$RUN_RC" "a state file holding two documents is refused"
    assert_contains "$RUN_OUT" "want one JSON document" "the error says why"
    run "$dir" record "$WORK/absent.json"
    assert_exit 1 "$RUN_RC" "a missing state file is refused"
    assert_equals "1" "$(command find "$dir" -type f | command grep -c .)" "no refused call wrote a file"
    # A directory path that is a file: the real cause must reach the caller.
    state "$WORK/r.json" 9 '{"at":"2026-01-05T10:00:00Z","r_measured":3}'
    run "$WORK/empty.json" record "$WORK/r.json"
    assert_exit 1 "$RUN_RC" "an unusable row directory is an error"
    assert_not_contains "$RUN_OUT" "already recorded" "and is not reported as a duplicate"
}

test_failed_write_leaves_no_row() {
    jq_missing && {
        skip_test "jq absent"
        return 0
    }
    local dir="$WORK/full"
    state "$WORK/w.json" 9 '{"at":"2026-01-06T10:00:00Z","r_measured":3}'
    # A zero file-size limit stands in for a full disk: the create works and the
    # write fails.
    RUN_RC=0
    RUN_OUT="$(
        trap '' XFSZ
        ulimit -f 0
        HANDOFF_R_DIR="$dir" "$REAL_BASH" "$HANDOFF_R" record "$WORK/w.json" 2>&1
    )" || RUN_RC=$?
    assert_exit 1 "$RUN_RC" "a failed write is an error"
    assert_contains "$RUN_OUT" "could not write" "the error says the write failed"
    assert_equals "" "$(command find "$dir" -type f)" "no partial row is left behind"
    run "$dir" record "$WORK/w.json"
    assert_exit 0 "$RUN_RC" "the same handoff can then be recorded"
}

test_usage_errors() {
    local args
    for args in "" "record" "record a b" "print x" "bogus"; do
        # shellcheck disable=SC2086 # word splitting builds the argument list
        run "$WORK" $args
        assert_exit 1 "$RUN_RC" "'$args' is a usage error"
        assert_contains "$RUN_OUT" "usage:" "'$args' prints the usage line"
    done
}

test_record_needs_jq() {
    # PATH holds only dirname, the one external the script runs before the check.
    local bin="$WORK/nojq"
    command mkdir -p "$bin"
    command ln -s "$(command -v dirname)" "$bin/dirname"
    state "$WORK/j.json" 9 '{"at":"2026-01-02T10:00:00Z","r_measured":3}'
    RUN_RC=0
    RUN_OUT="$(command env -uBASH_ENV PATH="$bin" HANDOFF_R_DIR="$WORK/nojq-rows" \
        "$REAL_BASH" "$HANDOFF_R" record "$WORK/j.json" 2>&1)" || RUN_RC=$?
    assert_exit 2 "$RUN_RC" "a missing jq is exit 2"
    assert_contains "$RUN_OUT" "jq is required" "the error names jq"
}

test_print_orders_and_rejects() {
    local dir="$WORK/print"
    command mkdir -p "$dir"
    run "$dir" print
    assert_exit 1 "$RUN_RC" "an empty directory is an error, not an empty table"
    command printf '2026-01-02\t10\t1\t1\t1\tthird\n' >"$dir/10-x.tsv"
    command printf '2026-01-02\t9\t1\t1\t1\tsecond\n' >"$dir/9-x.tsv"
    command printf '2026-01-01\t11\t1\t1\t1\tfirst\n' >"$dir/11-x.tsv"
    run "$dir" print
    assert_exit 0 "$RUN_RC" "well-formed rows print"
    assert_equals "first second third " \
        "$(command printf '%s\n' "$RUN_OUT" | command awk -F' [|] ' 'NR > 2 { sub(/ [|]$/, "", $6); printf "%s ", $6 }')" \
        "rows are ordered by date, then by issue number"
    command printf '2026-01-01\t11\t1\t1\t1\tfirst' >"$dir/11-x.tsv"
    command printf '2026-01-01\t10\t1\t1\t1\tzeroth' >"$dir/10-w.tsv"
    run "$dir" print
    assert_equals "6" "$(command printf '%s\n' "$RUN_OUT" | command grep -c '^|')" \
        "rows without a trailing newline stay separate"
    command printf '2026-01-01\t11\t1\t1\t1\told2\n' >"$dir/11-2026-01-01-02.tsv"
    command printf '2026-01-01\t11\t1\t1\t1\told1\n' >"$dir/11-2026-01-01-01.tsv"
    command printf '2026-01-01\t11\t1\t1\t1\tnew\n' >"$dir/11-2026-01-01T090000Z.tsv"
    run "$dir" print
    assert_equals "old1 old2 new " \
        "$(command printf '%s\n' "$RUN_OUT" | command awk '$(NF-1) ~ /^(old|new)/ { printf "%s ", $(NF-1) }')" \
        "migrated rows print before rows recorded later the same day"
    local bad
    for bad in '2026-01-01\t1\t1\t1\t1\n' '2026-01-01\t1\t\t1\t1\tn\n' '2026-01-01\t1\t1\t1\t1\tn\n2026-01-01\t1\t1\t1\t1\tn\n' ''; do
        command printf '%b' "$bad" >"$dir/bad.tsv"
        run "$dir" print
        assert_exit 1 "$RUN_RC" "malformed row '$bad' is an error"
        assert_contains "$RUN_OUT" "bad.tsv" "the error names the file"
    done
}

test_committed_rows_are_complete() {
    # Naming this directory, slash included, is what selects this gate for a push
    # that adds a record (narrow_tokens in tests/lib/narrow.sh, #1896).
    local rows="$REPO_ROOT/docs/verification/handoff-r-tally-1058/" files
    RUN_RC=0
    RUN_OUT="$(command env -uHANDOFF_R_DIR "$REAL_BASH" "$HANDOFF_R" print 2>&1)" || RUN_RC=$?
    assert_exit 0 "$RUN_RC" "every committed row is well formed"
    files="$(command find "$rows" -name '*.tsv' | command grep -c .)"
    assert_equals "$files" "$(command printf '%s\n' "$RUN_OUT" | command grep -c '^| [0-9]')" \
        "print reads every record in the committed directory"
    assert_contains "$RUN_OUT" "| 2026-09-16 | #1056 | — | — | 3 | read state file, plan, and corpus |" \
        "the withheld-figures row kept its dashes"
    assert_contains "$RUN_OUT" "| 2026-12-23 | #1651 | 232987 | 133 | 3 |" "the row missing from the old table is present"
    # The not-contains check passes on a missing file, so prove the doc is there.
    assert_file_contains "$REPO_ROOT/docs/verification/handoff-r-tally-1058.md" "bin/handoff-r.sh print" \
        "the doc says how to read all rows"
    assert_file_not_contains "$REPO_ROOT/docs/verification/handoff-r-tally-1058.md" "| 2026-" \
        "the doc no longer holds rows"
}

run_test test_two_branches_merge_clean "two branches that each record a handoff merge clean"
run_test test_shared_table_control_conflicts "control: the old shared table conflicts"
run_test test_record_writes_the_marker_values "record copies the marker's values"
run_test test_record_refuses "record refuses duplicates and unusable markers"
run_test test_failed_write_leaves_no_row "a failed write leaves no partial row"
run_test test_usage_errors "bad arguments print the usage line"
run_test test_record_needs_jq "record without jq is exit 2"
run_test test_print_orders_and_rejects "print orders rows and rejects malformed ones"
run_test test_committed_rows_are_complete "the committed rows all print"

generate_report
