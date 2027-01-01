#!/usr/bin/env bash
# Test sandboxes refuse an empty path (#1926).
#
# `git -C ""` and, before bash 5.3, `cd ""` succeed and stay in the current
# directory, so a test whose sandbox variable came back empty runs its command in
# the real checkout. Two guards prevent that:
#   - tests/lib/hermetic-env.sh replaces `cd` in every suite that loads the harness;
#   - everything that function cannot reach spells the path `"${x:?}"`.
#
# The scan reports each site with neither guard:
#   1. `-C "$x"`, for git and for any wrapper around it. An unquoted empty one takes
#      the next word as its path and fails, so it is not reported;
#   2. `cd "$x"` or `cd $x` where the harness function is absent: a file that never
#      loads the harness, a library or fragment such a file names, or the body of a
#      `-c` string, which another shell runs;
#   3. `command cd` or `builtin cd` on a path like that, which skips the function.
#
# Only a path that is nothing but one expansion counts, in any quotes and with any
# operator but `:?`: an empty "$x/sub" is "/sub", which is not the checkout.
# $REPO_ROOT, $PROJECT_ROOT and $SCRIPT_DIR are the checkout by design.
#
# Not seen: a script a test writes to a file and then runs, a path from a command
# substitution, and a fallback that holds a quote or a brace ("${x:-${y}}").
#
# Deliberate exception: `# lint-allow-unguarded-sandbox: <reason>` on the line.
# The reason is required.

set -euo pipefail

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=bin/bounded-run.sh
source "$SCRIPT_DIR/../bin/bounded-run.sh"

test_suite "Test sandboxes refuse an empty path (#1926)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/lint-sandbox-entry.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# Below the real count (650+), so a broken scan fails and a removed test does not.
MIN_GUARDED=400

# scan_files HARNESS FILE... — print `bad<TAB>file:line: text` per unguarded site
# and `ok` per `-C "${x:?}"`. HARNESS is 1 when those files' shells have the function.
scan_files() {
    local harness="$1"
    shift
    [ "$#" -gt 0 ] || return 0
    command awk -v harness="$harness" '
    function fixed_root(name) {
        gsub(/[^A-Za-z0-9_]/, "", name)
        return name == "REPO_ROOT" || name == "PROJECT_ROOT" || name == "SCRIPT_DIR"
    }
    function report() {
        if ($0 !~ /# lint-allow-unguarded-sandbox: *[^ ]/) print "bad\t" FILENAME ":" FNR ": " $0
    }
    # The opening quote of TEXT: a double or single one, an escaped double, or "".
    function opening(text) {
        return match(text, /^(\\"|"|\047)/) ? substr(text, 1, RLENGTH) : ""
    }
    function guarded(text) { return text ~ /^(\\"|"|\047)?\\?[$][{][A-Za-z0-9_]+(\[[^]]*\])?:[?]/ }
    # The expansion at the start of TEXT when it is the whole path and can be empty,
    # else "".
    function whole_variable(text,    quote, name) {
        if (guarded(text)) return ""
        quote = opening(text)
        text = substr(text, length(quote) + 1)
        if (!match(text, /^\\?[$]([A-Za-z0-9_]+|[{][^{}"\047]*[}])/)) return ""
        name = substr(text, 1, RLENGTH)
        text = substr(text, RLENGTH + 1)
        if (quote != "") return substr(text, 1, length(quote)) == quote ? name : ""
        return text ~ /^([ \t;&|)"\047]|$)/ ? name : ""
    }
    function quotes(text) { return gsub(/\047/, "", text) }
    FNR == 1 { in_string = "" }
    # The rest of the line is inside a double-quoted `-c` string.
    BEGIN { open_double = "-[a-z]*c +\"([^\"\\\\]|\\\\.)*$" }
    /^[ \t]*#/ { next }
    {
        text = $0
        while (match(text, /(^|[^A-Za-z0-9_-])-C +/)) {
            text = substr(text, RSTART + RLENGTH)
            if (opening(text) == "") continue
            path = whole_variable(text)
            if (guarded(text)) print "ok"
            else if (path != "" && !fixed_root(path)) report()
        }

        text = $0
        seen = ""
        while (match(text, /(^|[^A-Za-z0-9_.-])cd +(-[A-Za-z-]* +)*/)) {
            before = seen substr(text, 1, RSTART)
            seen = seen substr(text, 1, RSTART + RLENGTH - 1)
            text = substr(text, RSTART + RLENGTH)
            path = whole_variable(text)
            if (path == "" || fixed_root(path)) continue
            other_shell = in_string != "" || before ~ open_double || (before ~ /-[a-z]*c +\047/ && quotes(before) % 2)
            if (!harness || other_shell || before ~ /(command|builtin) *$/) report()
        }

        # A `-c` string that opens at the end of a line runs to the next quote.
        if (in_string == "single") { if ($0 ~ /\047/) in_string = "" }
        else if (in_string == "double") { if ($0 ~ /(^|[^\\])"/) in_string = "" }
        else if ($0 ~ /-[a-z]*c +\047[^\047]*$/) in_string = "single"
        else if ($0 ~ open_double) in_string = "double"
    }
    ' "$@"
}

LOADS_HARNESS='^[[:space:]]*(source|\.) .*lib/(harness|hermetic-env)\.sh'

# scan_tree ROOT — set BAD to the violations under ROOT and GUARDED to the count
# of guarded -C sites. Fails when a scan does.
#
# A file has the `cd` function when it loads the harness. A library or fragment has
# no shebang and takes the function from the file that sources it, so it lacks one
# when a top-level suite without the harness names it.
scan_tree() {
    local file name named first loaders bare="" row rows
    local with=() without=()
    loaders=$'\n'"$(command grep -rlE "$LOADS_HARNESS" "$1" --include='*.sh')"$'\n'
    for file in "$1"/*.sh; do
        case "$loaders" in *$'\n'"$file"$'\n'*) continue ;; esac
        bare="$bare$(command grep -v '^[[:space:]]*#' "$file" || true)"$'\n'
    done
    while IFS= read -r file; do
        name="${file#"$1"/}"
        case "$loaders" in
            *$'\n'"$file"$'\n'*)
                with+=("$file")
                continue
                ;;
        esac
        # hermetic-env.sh defines the function, so it holds the one real builtin.
        [ "$name" != lib/hermetic-env.sh ] || continue
        IFS= read -r first <"$file" || true
        case "$name" in
            lib/*) ;;
            */*) name="${name%%/*}" ;;
        esac
        # bash 3.2 parses this pattern only from a variable.
        named="/${name//./[.]}([^A-Za-z0-9_.-]|\$)"
        if [ "${first#\#!}" != "$first" ] || [[ "$bare" =~ $named ]]; then
            without+=("$file")
        else
            with+=("$file")
        fi
    done < <(command find "$1" -type f -name '*.sh' | command sort)

    BAD=""
    GUARDED=0
    # Captured, since the status of a `< <(…)` is lost and a failed scan has no rows.
    rows="$(scan_files 1 ${with[@]+"${with[@]}"} && scan_files 0 ${without[@]+"${without[@]}"})" || return 1
    while IFS= read -r row; do
        case "$row" in
            ok) GUARDED=$((GUARDED + 1)) ;;
            bad*) row="${row#bad?}" && BAD="$BAD${row#"$1"/}"$'\n' ;;
        esac
    done < <(command printf '%s\n' "$rows" | command sort)
}

test_sites_are_guarded() {
    scan_tree "$SCRIPT_DIR" || _fail "the scan stopped before the end"
    assert_equals "" "$BAD" \
        "every sandbox path is guarded (write \"\${x:?}\", or load tests/lib/harness.sh)"
    assert_true "[ $GUARDED -ge $MIN_GUARDED ]" "the scan found $GUARDED guarded sites (floor $MIN_GUARDED)"
}

# verdict HARNESS TEXT — "bad", "ok" or "" for a one-snippet file.
verdict() {
    command printf '%s\n' "$2" >"$SANDBOX/snippet"
    scan_files "$1" "$SANDBOX/snippet" | command cut -f1 | command sort -u
}

# Fixtures write @ for $, so this file does not trip its own scan.
test_scan_fires() {
    local text nl=$'\n'
    while IFS= read -r text; do
        text="${text//@/$}"
        assert_equals "bad" "$(verdict 1 "$text")" "flagged in a suite: $text"
    done <<'EOT'
git -C "@sb" commit -qm x
command git -C "@{sb}" status
g -C "@1" init -q
git -c user.name=t -C "@sb" add .
git -C "@REPO_ROOT" log; git -C "@sb" log
git -C "@sb" log # lint-allow-unguarded-sandbox:
(command cd "@sb" && run)
(builtin cd -- "@sb" && run)
bash -c 'cd "@1" && run' _ "@sb"
env X=1 "@BASH" -ec 'true; cd @1; run' _ "@sb"
assert_true "g -C '@sb' cat-file -e x"
bash -c "git -C \"@sb\" log"
bash -c "git -C \"\@1\" log" _ "@sb"
git -C "@{sb:-}" log
git -C "@{sb%/}" log
git -C "@{dirs[0]}" log
bash -c "cd '@sb' && run"
bash -c "cd \"@sb\" && run"
bash -c "true; cd @sb"
bash -c 'cd -P "@1" && run' _ "@sb"
EOT
    for text in "bash -c '|    cd \"@1\" && run|' _ x" "bash -c \"|    cd '@sb' && run|\""; do
        text="${text//@/$}"
        assert_equals "bad" "$(verdict 1 "${text//|/$nl}")" "flagged on a later line: $text"
    done
    while IFS= read -r text; do
        text="${text//@/$}"
        assert_equals "bad" "$(verdict 0 "$text")" "flagged without the harness: $text"
    done <<'EOT'
(cd "@sb" && run)
cd @sb || exit 1
    cd "@{sb}" &&
(cd "@{sb:-}" && run)
(cd -P "@sb" && run)
(cd -L -- "@sb" && run)
EOT
}

test_scan_stays_quiet() {
    local text nl=$'\n'
    while IFS= read -r text; do
        text="${text//@/$}"
        assert_not_contains "$(verdict 1 "$text")" "bad" "not flagged in a suite: $text"
    done <<'EOT'
(cd "@sb" && run)
git -C "@{sb:?}" commit
git -C "@{1:?no sandbox}" commit
git -C "@{dirs[0]:?}" commit
assert_true "g -C '@{sb:?}' log"
bash -c "cd '@{sb:?}' && run"
bash -c "run" && cd "@sb"
assert_true "(cd \"@sb\" && run)"
git -C "@sb/sub" commit
git -C "@REPO_ROOT" log
git -C "@PROJECT_ROOT" log
git -C "@SCRIPT_DIR" log
git -C @sb log
# git -C "@sb" commit
git -C "@sb" log # lint-allow-unguarded-sandbox: a documented reason
bash -c 'cd "@{1:?}" && run' _ "@sb"
bash -c 'run' && cd "@sb"
EOT
    for text in "bash -c '|    run|' _ x|(cd \"@sb\" && run)" "bash -c \"|    run|\"|(cd \"@sb\" && run)"; do
        text="${text//@/$}"
        assert_equals "" "$(verdict 1 "${text//|/$nl}")" "not flagged after a -c string closes: $text"
    done
    while IFS= read -r text; do
        text="${text//@/$}"
        assert_equals "" "$(verdict 0 "$text")" "not flagged without the harness: $text"
    done <<'EOT'
(cd "@{sb:?}" && run)
cd "@REPO_ROOT"
cd "@sb/sub"
cd - && run
cd -P "@{sb:?}"
ROOT="@(cd "@SCRIPT_DIR/.." && pwd)"
EOT
}

# The harness exemption follows who sources a file, so each route is a fixture.
test_harness_detection() {
    local t="$SANDBOX/tree" line='(cd "$sb" && run)'
    command mkdir -p "$t/lib" "$t/frags" "$t/bare-frags"
    command printf '%s\n' '#!/usr/bin/env bash' '. "$D/lib/harness.sh"' '. "$D/lib/good.sh"' "$line" >"$t/suite.sh"
    command printf '%s\n' '#!/usr/bin/env bash' '# lib/good.sh' '. "$D/lib/shared.sh"' \
        'for f in "$D"/bare-frags/*.sh; do . "$f"; done' "$line" >"$t/bare.sh"
    command printf '%s\n' "$line" | command tee "$t/lib/good.sh" "$t/lib/shared.sh" \
        "$t/frags/a.sh" "$t/bare-frags/a.sh" >/dev/null
    command printf '%s\n' '#!/usr/bin/env bash' "$line" >"$t/frags/run.sh"
    scan_tree "$t"
    assert_equals "bare-frags/a.sh:1: $line
bare.sh:5: $line
frags/run.sh:2: $line
lib/shared.sh:1: $line" "${BAD%$'\n'}" "only the files whose shell lacks the function are reported"
    # Only the second pass fails: the first one alone can meet the floor.
    assert_true "! (scan_files() { [ \$1 = 1 ]; }; scan_tree '$t')" "a failed scan is not a clean one"
}

# suite BODY [BEFORE [AFTER]] — run a suite with one test in a child, from a directory
# holding nothing. BEFORE and AFTER are lines around that test. OUT and RC are its
# output and status. SUITE_TMPDIR is its TMPDIR, $SANDBOX by default.
suite() {
    command rm -rf "$SANDBOX/cwd"
    command mkdir -p "$SANDBOX/cwd"
    command printf '%s\n' '#!/usr/bin/env bash' ". \"$SCRIPT_DIR/lib/harness.sh\"" 'sb=""' \
        "case_body() { $1" '}' "${2:-}" 'run_test case_body "the case"' "${3:-}" 'generate_report' >"$SANDBOX/suite.sh"
    RC=0
    OUT="$(cd "$SANDBOX/cwd" && bounded_run 60 env TMPDIR="${SUITE_TMPDIR-$SANDBOX}" bash "$SANDBOX/suite.sh" 2>&1)" || RC=$?
}

test_guard_stops_the_command() {
    local body
    while IFS= read -r body; do
        suite "$body"
        assert_true "[ ! -e '$SANDBOX/cwd/ran' ]" "the command did not run: $body"
        assert_true "[ $RC -ne 0 ]" "the suite failed: $body"
        assert_contains "$OUT" "refused cd to an empty path at $SANDBOX/suite.sh:" "the site is named: $body"
        # The count, since the refusal prints between the name of the test and its PASS.
        assert_not_contains "$OUT" "Passed:  1" "the test itself is the one that fails: $body"
    done <<'EOT'
(cd "$sb" && : >ran)
(cd "$sb"; : >ran) || true
(cd $sb; : >ran) 2>/dev/null || true
out="$(cd "$sb" && : >ran)" || rc=$?
if (cd -- "$sb" && : >ran); then :; fi
(cd -- $sb; : >ran) || true
(cd -P $sb; : >ran) || true
cat < <(cd "$sb"; : >ran)
cd "$sb" || true; : >ran
EOT
    # The last one ended its suite, so nothing there cleared the record.
    command rm -f "$SANDBOX"/librarian-cd-refused.*
    suite ':' '(cd "$sb" && : >ran) || true'
    assert_true "[ $RC -ne 0 ]" "a refusal before the first test fails the suite"
    # No test is left to fail here, so generate_report has to count it.
    suite ':' '' '(cd "$sb" && : >ran) || true'
    assert_true "[ $RC -ne 0 ]" "a refusal after the last test fails the suite"
    assert_contains "$OUT" "the case ... PASS" "the test before it still passes"
    assert_contains "$OUT" "about to run outside its sandbox" "the report says what happened"
    assert_contains "$OUT" "Failed:  1" "and counts it"
    suite 'skip_test "no tool"' '' '(cd "$sb" && : >ran) || true'
    assert_contains "$OUT" "Skipped: 1" "a skip before it is still counted"
    assert_equals "" "$(command find "$SANDBOX" -name 'librarian-cd-refused.*')" "no marker is left behind"
    # Without the function the same command does run, or the cases above prove nothing.
    # `;` and not `&&`, because an empty `cd` fails from bash 5.3 on.
    suite '(builtin cd "$sb" 2>/dev/null; : >ran)' # lint-allow-unguarded-sandbox: the unguarded control
    assert_true "[ -e '$SANDBOX/cwd/ran' ]" "control: the builtin runs the command in the current directory"
    assert_equals "0" "$RC" "control: and the suite passes"
}

# The marker's name can be guessed, and TMPDIR need not be absolute or exist.
test_refusal_marker_is_safe() {
    local refuse='(cd "$sb"; : >ran) || true' SUITE_TMPDIR="$SANDBOX" target="$SANDBOX/theirs"
    command printf 'their words\n' >"$target"
    suite "ln -s '$target' \"\$CD_REFUSED\"; $refuse"
    assert_equals "their words" "$(command cat "$target")" "a planted link is not written through"
    assert_not_contains "$OUT" "their words" "nor read through"
    assert_contains "$OUT" "Failed:  1" "and the test fails"
    suite "ln -s '$SANDBOX/absent' \"\$CD_REFUSED\"; $refuse"
    assert_true "[ ! -e '$SANDBOX/absent' ]" "nor is a dangling one"
    assert_contains "$OUT" "Failed:  1" "and the test fails"
    # A FIFO has no other end, so opening it would block until the limit.
    suite "mkfifo \"\$CD_REFUSED\"; $refuse"
    assert_contains "$OUT" "Failed:  1" "a planted FIFO fails the test and does not block it"
    assert_contains "$OUT" "something else is at $SANDBOX/librarian-cd-refused." "and the report says so"
    command mkdir "$SANDBOX/their-dir"
    suite "ln -s '$SANDBOX/their-dir' \"\$CD_REFUSED\"; $refuse"
    assert_true "command rmdir '$SANDBOX/their-dir'" "nothing is written in a directory behind a planted link"
    assert_contains "$OUT" "Failed:  1" "and the test fails"
    suite "mkdir \"\$CD_REFUSED\"; $refuse"
    assert_true "command rmdir '$SANDBOX'/librarian-cd-refused.*" "nor in a planted directory"
    assert_contains "$OUT" "Passed:  0" "and the suite still reports the failure"
    assert_true "[ $RC -ne 0 ]" "and fails"
    # exec keeps the PID, so the record is there when the harness loads.
    suite ':'
    OUT="$(bounded_run 60 env TMPDIR="$SANDBOX" bash -c \
        'ln -s stale "$TMPDIR/librarian-cd-refused.$$" && exec bash "$1"' _ "$SANDBOX/suite.sh" 2>&1)" || true
    assert_contains "$OUT" "Passed:  1" "a record left by an earlier run is cleared"
    OUT="$(bounded_run 60 env TMPDIR="$SANDBOX" bash -c \
        'mkdir "$TMPDIR/librarian-cd-refused.$$" && exec bash "$1"' _ "$SANDBOX/suite.sh" 2>&1)" || true
    assert_contains "$OUT" "Passed:  0" "one that cannot be cleared fails every test"
    command rmdir "$SANDBOX"/librarian-cd-refused.*
    suite "(PATH=; cd \"\$sb\"; : >ran) 2>/dev/null || true"
    assert_contains "$OUT" "refused cd to an empty path at" "a test that cuts PATH still leaves the record"
    suite "mkdir stub; : >stub/ln; chmod +x stub/ln; (PATH=\"\$PWD/stub:\$PATH\"; $refuse) 2>/dev/null"
    assert_contains "$OUT" "refused cd to an empty path at" "and so does one that stubs ln"
    for SUITE_TMPDIR in . /no/such/dir; do
        suite "mkdir sub; cd sub; $refuse"
        assert_contains "$OUT" "Failed:  1" "TMPDIR=$SUITE_TMPDIR: the refusal is still seen"
        assert_not_contains "$OUT" "Passed:  1" "TMPDIR=$SUITE_TMPDIR: by the test itself"
    done
}

test_guard_leaves_other_paths_alone() {
    command mkdir -p "$SANDBOX/a dir"
    suite "(cd '$SANDBOX/a dir' && : >made) && ! (cd /no/such/dir 2>/dev/null) && (cd / && cd - >/dev/null && : >ran)"
    assert_equals "0" "$RC" "a real path, a missing one and \`cd -\` behave as the builtin"
    assert_true "[ -e '$SANDBOX/a dir/made' ] && [ -e '$SANDBOX/cwd/ran' ]" "and both commands ran"
    assert_equals "" "$(command find "$SANDBOX" -name 'librarian-cd-refused.*')" "no marker is left behind"
}

test_git_stays_local() {
    local out
    command git init -q "$SANDBOX/repo"
    assert_true "command git ls-remote 'file://$SANDBOX/repo'" "file:// is allowed"
    # .invalid never resolves, so even a broken guard makes no connection.
    out="$(command git ls-remote https://host.invalid/x.git 2>&1)" || true
    assert_contains "$out" "transport 'https' not allowed" "https is refused before any connection"
    out="$(command git ls-remote ssh://host.invalid/x.git 2>&1)" || true
    assert_contains "$out" "transport 'ssh' not allowed" "ssh is refused before any connection"
}

run_test test_sites_are_guarded "every sandbox entry under tests/ is guarded"
run_test test_scan_fires "the scan flags each unguarded spelling"
run_test test_scan_stays_quiet "the scan accepts guarded paths and reasoned exceptions"
run_test test_harness_detection "a file without the harness is scanned as such"
run_test test_guard_stops_the_command "an empty cd runs nothing and fails the test"
run_test test_refusal_marker_is_safe "the record of a refusal cannot be redirected or lost"
run_test test_guard_leaves_other_paths_alone "every other cd is unchanged"
run_test test_git_stays_local "git reaches local repositories only"

generate_report
