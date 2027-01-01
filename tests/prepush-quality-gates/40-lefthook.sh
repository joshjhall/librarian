# shellcheck shell=bash
# pre-push wrapper through lefthook itself: lefthook.yml, the script it runs
# (bin/lefthook/pre-push/quality-gates.sh), and a push through the real lefthook.
#
# Sourced, not executed: dispatched by tests/validate-prepush-quality-gates.sh,
# which sources tests/lib/prepush-quality-gates-sandbox.sh first.

# hook_filters <lefthook.yml> — every key that filters paths on the pre-push hook
# or on its quality-gates entry, plus NO-ENTRY when that entry is not a script.
hook_filters() {
    command awk '
        /^[^ #]/ { inp = ($0 == "pre-push:"); ins = inq = 0 }
        inp && /^  [^ #]/ { ins = ($0 == "  scripts:"); inq = 0 }
        inp && /^    [^ #]/ { inq = (ins && $0 == "    quality-gates.sh:"); if (inq) found = 1 }
        inp && /^  (glob|exclude|files|exclude_tags|only|skip):/ { print $1 }
        inq && /^      (glob|exclude|files|file_types|root|only):/ { print $1 }
        END { if (!found) print "NO-ENTRY" }' "$1"
}

test_lefthook_does_not_filter_paths() {
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml" k
    assert_equals "" "$(hook_filters "$hook")" "quality-gates is a script and lefthook filters none of its paths"
    for k in glob exclude files file_types root only; do
        K="      $k: x" command awk '{ print } $0 == "    quality-gates.sh:" { print ENVIRON["K"] }' "$hook" >"$fx"
        assert_equals "$k:" "$(hook_filters "$fx")" "a $k filter on the script is reported"
    done
    for k in glob exclude files exclude_tags only skip; do
        K="  $k: x" command awk '{ print } $0 == "pre-push:" { print ENVIRON["K"] }' "$hook" >"$fx"
        assert_equals "$k:" "$(hook_filters "$fx")" "a hook-level $k filter is reported"
    done
    command sed 's/^  scripts:/  commands:/' "$hook" >"$fx"
    assert_equals "NO-ENTRY" "$(hook_filters "$fx")" "a command, which lefthook skips on a deletion, is reported"
}

# hook_entry <lefthook.yml> — the pre-push quality-gates.sh entry's own lines,
# without comments and blank lines.
hook_entry() {
    command awk '
        /^[[:space:]]*(#|$)/ { next }
        /^[^ ]/ { inp = ($0 == "pre-push:"); ins = inq = 0; next }
        inp && /^  [^ ]/ { ins = ($0 == "  scripts:"); inq = 0; next }
        inp && /^    [^ ]/ { inq = (ins && $0 == "    quality-gates.sh:"); next }
        inq { print }' "$1"
}

test_lefthook_entry_is_exact() {
    # The whole entry, so nothing in it can change unseen (#1709). Without
    # use_stdin the wrapper gets no refs. Any skip but the node one can stop the
    # suite from starting. A key added on purpose is added here too.
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml" want no_stdin
    local stdin='      use_stdin: true' node='        - run: "! command -v node >/dev/null 2>&1"'
    want="      runner: bash
$stdin
      skip:
$node"
    no_stdin="      runner: bash
      skip:
$node"
    assert_equals "$want" "$(hook_entry "$hook")" "quality-gates.sh reads stdin and skips only without node"

    # fx_entry <awk program> — the entry after that edit. Each edit must land.
    fx_entry() {
        STDIN="$stdin" NODE="$node" command awk "$1" "$hook" >"$fx"
        command cmp -s "$hook" "$fx" && echo "EDIT-DID-NOT-LAND"
        hook_entry "$fx"
    }
    assert_equals "$no_stdin" "$(fx_entry '$0 == ENVIRON["STDIN"] { sub(/use_stdin/, "# use_stdin") } { print }')" \
        "a commented-out use_stdin is noticed"
    assert_equals "$no_stdin" "$(fx_entry '$0 == ENVIRON["STDIN"] { next } { print } /^    (typos|validate-manifests):$/ { print ENVIRON["STDIN"] }')" \
        "a use_stdin on another entry does not count"
    assert_equals "$want
        - ref: main" "$(fx_entry '{ print } $0 == ENVIRON["NODE"] { print "        - ref: main" }')" \
        "an extra skip condition is noticed"
    assert_equals "      runner: bash
$stdin
      skip: true" "$(fx_entry '$0 == ENVIRON["NODE"] { next } /^    quality-gates.sh:$/ { q = 1 } q && $0 == "      skip:" { $0 = $0 " true"; q = 0 } { print }')" \
        "skip: true is noticed"
}

# hook_script <lefthook.yml> — where lefthook looks for the quality-gates script.
hook_script() {
    command awk '/^source_dir: / { print $2 "/pre-push/quality-gates.sh" }' "$1"
}

test_lefthook_finds_the_script() {
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml"
    assert_equals "bin/lefthook/pre-push/quality-gates.sh" "$(hook_script "$hook")" "source_dir leads to the script"
    assert_true "[ -x '$REPO_ROOT/$(hook_script "$hook")' ]" "and it is there, executable"
    command awk '!/^source_dir:/' "$hook" >"$fx"
    assert_equals "" "$(hook_script "$fx")" "a removed source_dir is noticed"
}

test_script_passes_everything_through() {
    # The script lefthook runs, without lefthook, so CI checks it too.
    local d="$SANDBOX/shim" remote rc
    command mkdir -p "$d/bin"
    command printf '#!/usr/bin/env bash\nprintf "%%s|%%s" "$1" "$(cat)" >"%s/got"\nexit 3\n' "$d" >"$d/bin/prepush-quality-gates.sh"
    for remote in origin 'https://h/r?a=1&b=$HOME' 'x;true' "it's a"; do
        command rm -f "$d/got"
        rc=0
        (cd "$d" && command printf 'refs' | "$REAL_BASH" "$REPO_ROOT/bin/lefthook/pre-push/quality-gates.sh" "$remote" url) >/dev/null 2>&1 || rc=$?
        assert_equals "$remote|refs" "$(command cat "$d/got" 2>/dev/null)" "the wrapper gets the remote literally, and the refs on stdin: $remote"
        assert_equals "3" "$rc" "and a red gate stays red: $remote"
    done
}

# require_tool <tool> — true when it is on PATH. Otherwise the test skips, or
# fails under LIBRARIAN_LEFTHOOK_REQUIRED=1: CI installs these tools, so a missing
# one there means the test silently stopped running (#1708).
require_tool() {
    command -v "$1" >/dev/null 2>&1 && return 0
    if [ "${LIBRARIAN_LEFTHOOK_REQUIRED:-}" = 1 ]; then
        _fail "$1 is not installed, and LIBRARIAN_LEFTHOOK_REQUIRED=1 needs it"
    else
        skip_test "$1 not installed"
    fi
    return 1
}

test_a_missing_tool_fails_where_required() {
    # In a subshell, so the fixture's verdict is not this test's.
    verdict() { (LIBRARIAN_LEFTHOOK_REQUIRED="$1" && { require_tool "$2" >/dev/null || :; } && echo "$TEST_STATUS"); }
    local start="$TEST_STATUS"
    assert_equals "failed" "$(verdict 1 no-such-tool-1708)" "a missing tool fails the test where it is required"
    assert_equals "skipped" "$(verdict "" no-such-tool-1708)" "and skips it elsewhere"
    assert_equals "$start" "$(verdict 1 bash)" "control: a present tool does neither"
}

test_real_lefthook_push() {
    # This repo's lefthook.yml and script, real pushes, a stub wrapper that
    # exits with the status in $SANDBOX/rc. The other pre-push commands are excluded:
    # they fail in this fixture, and would block the push whatever the stub returned.
    require_tool lefthook || return 0
    # lefthook.yml skips the script without node.
    require_tool node || return 0
    local L="$SANDBOX/lh" url="$SANDBOX/r;true&x=\$HOME'.git" out rc
    l() { env "${GIT_SCRUB[@]/#/-u}" -uLEFTHOOK \
        LEFTHOOK_EXCLUDE=validate-manifests,typos,dprint-check,taplo-check git -C "${L:?}" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
    env "${GIT_SCRUB[@]/#/-u}" git init -q --bare "$url"
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$L"
    l checkout -q -B main
    command mkdir -p "$L/bin" "$L/docs"
    command cp "$REPO_ROOT/lefthook.yml" "$L/"
    command cp -R "$REPO_ROOT/bin/lefthook" "$L/bin/"
    command printf '#!/usr/bin/env bash\nprintf "%%s|%%s" "$1" "$(cat)" >"%s/got"\nexit "$(cat "%s/rc")"\n' "$SANDBOX" "$SANDBOX" >"$L/bin/prepush-quality-gates.sh"
    echo a >"$L/bin/a.sh"
    l add -A && l commit -qm one
    l remote add origin "$url"
    l push -q -u origin main
    l rm -q bin/a.sh && l commit -qm "delete only"
    # Installed last: the commit hooks would judge the fixture's commits.
    (cd "$L" && env "${GIT_SCRUB[@]/#/-u}" lefthook install) >/dev/null 2>&1

    command rm -f "$SANDBOX/got"
    echo 3 >"$SANDBOX/rc"
    rc=0
    out="$(l push origin main 2>&1)" || rc=$?
    assert_file_exists "$SANDBOX/got" "a push that only deletes a file starts the hook"
    assert_equals "origin|refs/heads/main $(l rev-parse main) refs/heads/main $(l rev-parse main~1)" \
        "$(command cat "$SANDBOX/got" 2>/dev/null)" "it gets the remote's name, and the refs on stdin"
    assert_equals "1" "$rc" "and a red gate blocks the push: $out"

    command rm -f "$SANDBOX/got"
    rc=0
    l push "$url" main >/dev/null 2>&1 || rc=$?
    assert_contains "$(command cat "$SANDBOX/got" 2>/dev/null)" "$url|refs/heads/main" "a URL with shell characters arrives literally"
    assert_equals "1" "$rc" "and a red gate stays red"

    echo 0 >"$SANDBOX/rc"
    rc=0
    out="$(l push origin main 2>&1)" || rc=$?
    assert_equals "0" "$rc" "control: the same push passes when the gate is green: $out"

    command rm -f "$SANDBOX/got"
    l push -q origin main >/dev/null 2>&1 || :
    assert_equals "origin|" "$(command cat "$SANDBOX/got" 2>/dev/null)" "an up-to-date push runs the hook with no refs"
}

test_lefthook_shows_the_wait() {
    # Without follow, lefthook prints nothing until the hook ends, so a push that
    # waits for a slot (#1604) looks hung.
    local block
    block="$(command awk '/^[^ #]/ { inp = ($0 == "pre-push:") } inp' "$REPO_ROOT/lefthook.yml")"
    assert_contains "$block" "quality-gates.sh:" "the pre-push block was found"
    assert_contains "$block" "
  follow: true
" "pre-push output is shown as it is printed"
}

test_wrapper_is_executable() {
    assert_true "[ -x '$WRAPPER' ]" "bin/prepush-quality-gates.sh is executable"
}
