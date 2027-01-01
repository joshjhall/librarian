#!/usr/bin/env bash
# Per-fragment selection inside a split suite (#1330): tests/lib/fragment-select.sh
# and the dispatch filter it feeds in tests/lib/fragments.sh's run_fragment_test.
#
# A fixture tree pins each mapping rule and each fail-toward-all rule with a
# case that would select the WRONG set if the rule were missing — the alias case
# fails without alias tokens, the `$WORKDIR` case fails with a substring match,
# the helper case fails without the shared-library indirection, and so on. Then
# the real tree: a golem-launch.sh push selects the launch fragments and not the
# work-registry one, and a real narrowed run of validate-golem-scripts.sh
# dispatches one fragment, says so, and still exits 0.
#
# Lives in shard 20-golem beside validate-golem-scripts.sh: its real-run case
# sources golem-sandbox.sh, which must stay in that one sequential shard.
#
# Pure bash + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SELECT_LIB="$SCRIPT_DIR/lib/fragment-select.sh"
FRAGMENTS_LIB="$SCRIPT_DIR/lib/fragments.sh"
GOLEM_SUITE="$SCRIPT_DIR/validate-golem-scripts.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "per-fragment selection in a split suite (#1330)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/frag-select-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# --- Fixture tree ------------------------------------------------------------
# root/tests/validate-x.sh            entry: SCRIPTS + four aliases
# root/tests/x-frags/NN-*.sh          five fragments
# root/tests/lib/x-sandbox.sh         shared lib: two helpers + one top-level line
# root/plugins/p/scripts/*.sh         gamma sources base; the rest stand alone
FX="$SANDBOX/root"
FX_ENTRY="$FX/tests/validate-x.sh"
FX_FRAGS="$FX/tests/x-frags"
FX_LIB="$FX/tests/lib/x-sandbox.sh"
FX_SCRIPTS="$FX/plugins/p/scripts"

build_fixture() {
    command mkdir -p "$FX_FRAGS" "$FX/tests/lib" "$FX_SCRIPTS"
    # shellcheck disable=SC2016  # fixture text, never expanded here
    {
        command printf '%s\n' 'SCRIPTS="$REPO_ROOT/plugins/p/scripts"'
        command printf '%s\n' '    ALPHA="$SCRIPTS/alpha.sh"'
        command printf '%s\n' '    WORK="$SCRIPTS/work.sh"'
        command printf '%s\n' '    ORPHAN="$SCRIPTS/orphan.sh"'
    } >"$FX_ENTRY"
    # shellcheck disable=SC2016
    command printf '%s\n' 'test_a() { "$REAL_BASH" "$ALPHA"; }' >"$FX_FRAGS/10-a.sh"
    # shellcheck disable=SC2016
    command printf '%s\n' 'test_b() { cd "$WORKDIR"; run_beta; }' >"$FX_FRAGS/20-b.sh"
    # shellcheck disable=SC2016
    command printf '%s\n' 'test_c() { bash "$SCRIPTS/gamma.sh"; }' >"$FX_FRAGS/30-c.sh"
    # shellcheck disable=SC2016
    command printf '%s\n' 'test_d() { "$REAL_BASH" "${WORK}" list; }' >"$FX_FRAGS/40-d.sh"
    command printf '%s\n' 'test_e() { helper2; }' >"$FX_FRAGS/50-e.sh"
    # shellcheck disable=SC2016
    {
        command printf '%s\n' '# alpha.sh is only mentioned in this comment'
        command printf '%s\n' 'TOPVAR="$SCRIPTS/top.sh"'
        command printf '%s\n' 'run_beta() {'
        command printf '%s\n' '    "$REAL_BASH" "$SCRIPTS/beta.sh"'
        command printf '%s\n' '}'
        command printf '%s\n' 'helper2() {'
        command printf '%s\n' '    run_beta x'
        command printf '%s\n' '}'
    } >"$FX_LIB"
    local s
    for s in alpha beta base work orphan top; do
        command printf '%s\n' ': fixture script' >"$FX_SCRIPTS/$s.sh"
    done
    # shellcheck disable=SC2016
    command printf '%s\n' '. "$SCRIPT_DIR/base.sh"' >"$FX_SCRIPTS/gamma.sh"
}
build_fixture

FX_DECLARED="$(command printf '%s\n' 10-a.sh 20-b.sh 30-c.sh 40-d.sh 50-e.sh)"

# fx_select <path...> — run select_fragments over the fixture with the given
# changed paths. Prints `SEL:<sorted selection, space-joined>|` (empty = ALL)
# followed by the function's own line. The `|` makes every assertion EXACT:
# without it `SEL:10-a.sh` is a prefix of `SEL:10-a.sh 60-f.sh`, and an
# over-selection passes.
fx_select() {
    local list="$SANDBOX/changed.$$.$RANDOM"
    command printf '%s\n' "$@" >"$list"
    (
        # shellcheck source=tests/lib/fragment-select.sh
        . "$SELECT_LIB"
        # FX_STUB: a file sourced AFTER the lib, to replace one of its helpers
        # and drive select_fragments' own error branches end to end.
        if [ -n "${FX_STUB:-}" ]; then
            # shellcheck source=/dev/null
            . "$FX_STUB"
        fi
        # shellcheck source=tests/lib/fragments.sh
        . "$FRAGMENTS_LIB" # fragment_of, over the owners table below
        _FRAG_DIR="$FX_FRAGS"
        _FRAG_DECLARED="$FX_DECLARED"
        _FRAG_OWNERS="${FX_OWNERS:-}"
        out="$(
            PREPUSH_CHANGED_FILES="$list" select_fragments "$FX" "$FX_ENTRY" "$FX_SCRIPTS" "$FX_LIB" 2>&1
            command printf '\n#SEL#%s' "$_FRAG_SELECTED"
        )"
        sel="${out##*#SEL#}"
        command printf 'SEL:%s|\n%s\n' \
            "$(command printf '%s\n' "$sel" | command awk 'NF' | LC_ALL=C command sort | command tr '\n' ' ' | command sed 's/ $//')" \
            "${out%%#SEL#*}"
    )
}

# --- Mapping rules -----------------------------------------------------------

test_alias_selects_its_fragment() {
    local out
    out="$(fx_select plugins/p/scripts/alpha.sh)"
    assert_contains "$out" "SEL:10-a.sh|" "alpha.sh selects the fragment that says \$ALPHA, only"
    assert_contains "$out" "running 1 of 5 fragments" "and reports the narrowing"
}

test_alias_is_word_bounded() {
    local out
    out="$(fx_select plugins/p/scripts/work.sh)"
    assert_contains "$out" "SEL:40-d.sh|" \
        "work.sh selects \${WORK}, not the fragment that only says \$WORKDIR"
}

test_shared_lib_helper_is_followed() {
    local out
    out="$(fx_select plugins/p/scripts/beta.sh)"
    assert_contains "$out" "SEL:20-b.sh 50-e.sh|" \
        "beta.sh selects the fragment calling run_beta AND the one calling helper2 (transitive)"
}

test_sourcing_closure_is_followed() {
    local out
    out="$(fx_select plugins/p/scripts/base.sh)"
    assert_contains "$out" "SEL:30-c.sh|" "base.sh selects the fragment of gamma.sh, which sources it"
}

# Two hops: delta sources gamma sources base. A one-pass closure would stop at
# gamma and miss 70-g.sh, which only names delta.
test_sourcing_closure_is_transitive() {
    local out
    # shellcheck disable=SC2016  # fixture text, never expanded here
    command printf '%s\n' '. "$SCRIPT_DIR/gamma.sh"' >"$FX_SCRIPTS/delta.sh"
    # shellcheck disable=SC2016
    command printf '%s\n' 'test_g() { bash "$SCRIPTS/delta.sh"; }' >"$FX_FRAGS/70-g.sh"
    out="$(FX_DECLARED="$FX_DECLARED
70-g.sh" fx_select plugins/p/scripts/base.sh)"
    command rm -f "$FX_SCRIPTS/delta.sh" "$FX_FRAGS/70-g.sh"
    assert_contains "$out" "SEL:30-c.sh 70-g.sh|" "base.sh reaches delta.sh's fragment through gamma.sh"
}

test_fragment_file_selects_itself() {
    local out
    out="$(fx_select tests/x-frags/30-c.sh)"
    assert_contains "$out" "SEL:30-c.sh|" "an edited fragment selects exactly itself"
}

test_union_over_paths() {
    local out
    out="$(fx_select plugins/p/scripts/alpha.sh tests/x-frags/40-d.sh)"
    assert_contains "$out" "SEL:10-a.sh 40-d.sh|" "two changed paths select the union"
}

test_fragment_comment_is_not_a_dependency() {
    local out
    command printf '%s\n' '# alpha.sh is discussed here, never run' 'test_f() { :; }' >"$FX_FRAGS/60-f.sh"
    out="$(FX_DECLARED="$FX_DECLARED
60-f.sh" fx_select plugins/p/scripts/alpha.sh)"
    command rm -f "$FX_FRAGS/60-f.sh"
    assert_contains "$out" "SEL:10-a.sh|" "a fragment that only MENTIONS alpha.sh in a comment is not selected"
}

test_lib_comment_does_not_force_all() {
    local out
    out="$(fx_select plugins/p/scripts/alpha.sh)"
    assert_not_contains "$out" "ALL" "a shared-lib COMMENT naming alpha.sh runs nothing, so forces nothing"
}

# --- Fail toward running more ------------------------------------------------

assert_all() { # <out> <why-substring> <label>
    assert_contains "$1" "SEL:|" "$3: nothing is filtered"
    assert_contains "$1" "ALL 5 fragments" "$3: reported as ALL"
    assert_contains "$1" "$2" "$3: with the reason"
}

test_top_level_lib_line_forces_all() {
    assert_all "$(fx_select plugins/p/scripts/top.sh)" "top level of a shared library" "top.sh"
}

test_entry_only_name_forces_all() {
    assert_all "$(fx_select plugins/p/scripts/orphan.sh)" "but by no fragment" "an alias no fragment uses"
}

test_shared_plumbing_forces_all() {
    assert_all "$(fx_select tests/lib/harness.sh)" "shared suite plumbing" "tests/lib/**"
    assert_all "$(fx_select tests/validate-x.sh)" "shared suite plumbing" "the entry point"
    assert_all "$(fx_select plugins/p/scripts/alpha.sh tests/lib/x-sandbox.sh)" \
        "shared suite plumbing" "plumbing among mapped paths"
}

test_undeclared_fragment_forces_all() {
    assert_all "$(fx_select tests/x-frags/99-new.sh)" "not declared" "an undeclared fragment"
}

test_unsafe_path_characters_force_all() {
    assert_all "$(fx_select 'plugins/p/scripts/al|pha.sh')" "characters outside" "a path with a sed/ERE metachar"
}

test_matcher_error_is_not_no_match() {
    local rc=0
    (
        . "$SELECT_LIB"
        _frag_names '(' "$FX_FRAGS/10-a.sh"
    ) || rc=$?
    assert_equals "2" "$rc" "an invalid ERE reports 2 (error), distinct from 1 (no match)"
    rc=0
    (
        . "$SELECT_LIB"
        _frag_lib_expand '(' "$FX_LIB" >/dev/null
    ) || rc=$?
    assert_equals "2" "$rc" "a shared-lib matcher error forces ALL, never reads as no helper"
}

# The transitive phase reads grep's status out of a pipeline. It must surface a
# matcher error even when the CALLER has pipefail off (#1345) — without it the
# pipeline reports `sort`'s 0 and helpers are silently dropped. A PATH stub
# errors only on the transitive call (`grep -E --`, the one spelled with a bare
# `-E`); every other grep passes through to the real one.
test_transitive_matcher_error_without_caller_pipefail() {
    local rc=0 stub="$SANDBOX/stub-grep" real_grep mode
    real_grep="$(command -v grep)"
    command mkdir -p "$stub"
    {
        command printf '%s\n' '#!/usr/bin/env bash'
        command printf '%s\n' 'if [ "$1" = "-E" ]; then cat >/dev/null; exit 2; fi'
        command printf 'exec "%s" "$@"\n' "$real_grep"
    } >"$stub/grep"
    command chmod +x "$stub/grep"
    for mode in +o -o; do
        rc=0
        (
            set "$mode" pipefail
            PATH="$stub:$PATH"
            . "$SELECT_LIB"
            _frag_lib_expand 'beta\.sh' "$FX_LIB" >/dev/null
        ) || rc=$?
        assert_equals "2" "$rc" "a transitive-phase matcher error forces ALL (caller: set $mode pipefail)"
    done
}

test_unreadable_file_is_not_no_match() {
    local rc=0 unreadable="$SANDBOX/unreadable.sh"
    command printf '%s\n' 'test_u() { run_alpha; }' >"$unreadable"
    command chmod 000 "$unreadable"
    if [ -r "$unreadable" ]; then # root reads through mode 000
        command chmod 644 "$unreadable"
        skip_test "running as root: mode 000 does not make a file unreadable"
        return 0
    fi
    (
        . "$SELECT_LIB"
        _frag_names 'run_alpha' "$unreadable"
    ) || rc=$?
    assert_equals "2" "$rc" "an unreadable fragment reports 2, never a clean no-match"
    rc=0
    (
        . "$SELECT_LIB"
        _frag_lib_expand 'run_alpha' "$unreadable" >/dev/null
    ) || rc=$?
    command chmod 644 "$unreadable"
    assert_equals "2" "$rc" "an unreadable shared lib forces ALL, never reads as no helper"
}

test_matcher_error_reaches_select_fragments() {
    local stub="$SANDBOX/stub.sh"
    command printf '%s\n' '_frag_names() { return 2; }' >"$stub"
    assert_all "$(FX_STUB="$stub" fx_select plugins/p/scripts/alpha.sh)" \
        "matching plugins/p/scripts/alpha.sh against" "a per-fragment matcher error inside select_fragments"
    command printf '%s\n' '_frag_lib_expand() { return 2; }' >"$stub"
    assert_all "$(FX_STUB="$stub" fx_select plugins/p/scripts/alpha.sh)" \
        "or the match failed" "a shared-lib matcher error inside select_fragments"
}

test_never_runs_zero() {
    assert_all "$(fx_select README.md)" "never run zero" "a path no fragment names"
}

test_unset_or_unreadable_list() {
    local out
    out="$(
        . "$SELECT_LIB"
        _FRAG_DIR="$FX_FRAGS" _FRAG_DECLARED="$FX_DECLARED"
        unset PREPUSH_CHANGED_FILES
        select_fragments "$FX" "$FX_ENTRY" "$FX_SCRIPTS" "$FX_LIB"
        command printf 'SEL:%s|' "$_FRAG_SELECTED"
    )"
    assert_equals "SEL:|" "$out" "unset: silent, and nothing is filtered (CI / just test)"
    out="$(
        . "$SELECT_LIB"
        _FRAG_DIR="$FX_FRAGS" _FRAG_DECLARED="$FX_DECLARED"
        PREPUSH_CHANGED_FILES="$SANDBOX/does-not-exist" \
            select_fragments "$FX" "$FX_ENTRY" "$FX_SCRIPTS" "$FX_LIB"
        command printf 'SEL:%s|' "$_FRAG_SELECTED"
    )"
    assert_contains "$out" "ALL fragments — changed-file list unreadable" "unreadable: says ALL"
    assert_contains "$out" "SEL:|" "unreadable: nothing is filtered"
}

# --- An entry-point edit that only registers tests (#1875) --------------------
# A committed copy of an entry point, edited in the working tree by each case.

REG_ENTRY="$FX/tests/validate-reg.sh"
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
unset "${GIT_SCRUB[@]}" PREPUSH_CHANGED_BASE

reg_reset() {
    # shellcheck disable=SC2016  # fixture text, never expanded here
    command printf '%s\n' \
        'ALPHA="$SCRIPTS/alpha.sh"' \
        'source_fragments "$SCRIPT_DIR/x-frags" \' \
        '    10-a.sh \' \
        '    20-b.sh \' \
        '    40-d.sh' \
        '' \
        '# section' \
        'run_fragment_test test_a "a"' \
        'run_fragment_test test_b "b"' \
        '' \
        'generate_report' >"$REG_ENTRY"
}
reg_reset
git init -q "$FX" 2>/dev/null
git -C "${FX:?}" add -A
git -C "${FX:?}" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm base
REG_BASE="$(git -C "${FX:?}" rev-parse HEAD)"

# reg_edit <awk program> — rewrite the entry point from its committed text.
reg_edit() {
    reg_reset
    # A broken program would empty the file, which reads as "any other edit".
    command awk "$1" "$REG_ENTRY" >"$REG_ENTRY.new" && [ -s "$REG_ENTRY.new" ] ||
        assert_true false "reg_edit: the awk program failed: $1"
    command mv "$REG_ENTRY.new" "$REG_ENTRY"
}

# reg_select [<other changed path>...] — select with the edited entry point in the
# list, diffed from REG_FROM (default: the committed base). REG_FIRST is a path to
# list before it.
reg_select() {
    PREPUSH_CHANGED_BASE="${REG_FROM-$REG_BASE}" FX_ENTRY="$REG_ENTRY" FX_OWNERS="test_a	10-a.sh
test_b	20-b.sh
test_c	30-c.sh
test_d	40-d.sh
" fx_select ${REG_FIRST:+"$REG_FIRST"} tests/validate-reg.sh "$@"
}

test_added_registration_selects_its_owner() {
    local out
    reg_edit '{ print } /test_b /{ print "run_fragment_test test_d \"d: \\$X (#1)\"" }'
    out="$(reg_select)"
    assert_contains "$out" "SEL:40-d.sh|" "a new registration selects the fragment defining the test, only"
    out="$(reg_select plugins/p/scripts/alpha.sh)"
    assert_contains "$out" "SEL:10-a.sh 40-d.sh|" "plus what the other changed paths select"
}

test_added_list_entry_selects_that_fragment() {
    local out
    reg_edit '{ print } /20-b/{ print "    30-c.sh \\" } /test_b /{ print "run_fragment_test test_c \"c\"" }'
    out="$(reg_select plugins/p/scripts/alpha.sh)"
    assert_contains "$out" "SEL:10-a.sh 30-c.sh|" "an entry added mid-list, with its registration"
    reg_edit '{ print } /20-b/{ print "    30-c.sh \\" }'
    assert_contains "$(reg_select)" "SEL:30-c.sh|" "an entry added mid-list alone"
    reg_edit '/40-d/{ print $0 " \\"; print "    50-e.sh"; next } { print }'
    out="$(reg_select)"
    assert_contains "$out" "SEL:50-e.sh|" "an entry added at the end, where the old last line gains a backslash"
}

# reg_all <label> <awk program>
reg_all() {
    reg_edit "$2"
    assert_all "$(reg_select)" "the edit does more than register tests" "$1"
}

test_any_other_entry_edit_forces_all() {
    local add='/test_b /{ print "run_fragment_test test_d \"d\"" }'
    reg_all "a removed registration" '!/test_b /'
    reg_all "a removed registration beside an added one" "!/test_b /; $add"
    reg_all "a moved registration" '/test_a /{ held = $0; next } { print } /test_b /{ print held }'
    reg_all "a reworded description" '{ sub(/"b"/, "\"bb\""); print }'
    reg_all "a removed list entry" '!/20-b/'
    reg_all "a removed last list entry" "!/40-d/; $add"
    reg_all "a removed last list entry, as the last change" '/40-d/{ next } { print } /10-a/{ print "    30-c.sh \\" }'
    reg_all "a replaced last list entry" "/40-d/{ print \"    50-e.sh\"; next } { print } $add"
    reg_all "a moved last list entry" '/10-a/{ print "    40-d.sh \\" } /40-d/{ next } /20-b/{ print "    20-b.sh"; next } { print }'
    reg_all "code beside a registration" "{ print } $add /source_/{ x = 1 } /generate_report/{ print \"export X=1\" }"
    reg_all "a command after the description" '{ print } /test_b /{ print "run_fragment_test test_d \"d\"; X=1" }'
    reg_all "a command inside the description" '{ print } /test_b /{ print "run_fragment_test test_d \"$(x)\"" }'
    reg_all "an indented registration" '{ print } /test_b /{ print "    run_fragment_test test_d \"d\"" }'
    reg_all "no edit at all" '{ print }'
    reg_edit "{ print } $add"
    git -C "${FX:?}" config core.fileMode true
    command chmod +x "$REG_ENTRY"
    assert_all "$(reg_select)" "the edit does more than register tests" "a mode change beside a registration"
    command chmod -x "$REG_ENTRY"
}

# Comments and blank lines run nothing, so beside a registration they are ignored
# (#1880), unless they land where they would change what the shell reads.
test_added_comment_or_blank_is_ignored() {
    local out
    reg_edit '{ print } /test_b /{ print ""; print "# 40-d.sh (#1)"; print "  # shellcheck disable=SC2034"; print "run_fragment_test test_d \"d\"" }'
    assert_contains "$(reg_select)" "SEL:40-d.sh|" "a blank line and comments above the new registration"
    reg_edit '{ print } /test_b /{ print "run_fragment_test test_d \"d\""; print "# after"; print " " }'
    assert_contains "$(reg_select)" "SEL:40-d.sh|" "the same below it"
    reg_edit '{ print } /ALPHA/{ print "# note" } /40-d/{ print "# past the list" } /test_b /{ print "run_fragment_test test_d \"d\"" }'
    assert_contains "$(reg_select)" "SEL:40-d.sh|" "separate hunks: above the list and right after its last entry"
    reg_edit '/40-d/{ print $0 " \\"; print "    50-e.sh"; print "# past the list"; next } { print }'
    assert_contains "$(reg_select)" "SEL:50-e.sh|" "right after a last entry this edit added"

    # Alone it changes no test, so it adds nothing to what other paths select.
    reg_edit '{ print } /test_b /{ print ""; print "# note" }'
    out="$(reg_select plugins/p/scripts/alpha.sh)"
    assert_contains "$out" "SEL:10-a.sh|" "a comment-only edit beside a script: the script decides"
    out="$(REG_FIRST=plugins/p/scripts/alpha.sh reg_select)"
    assert_contains "$out" "SEL:10-a.sh|" "the same with the script listed first"
    assert_all "$(reg_select)" "never run zero" "a comment-only edit as the only change"
}

test_misplaced_comment_or_blank_forces_all() {
    local add='/test_b /{ print "run_fragment_test test_d \"d\"" }' line
    for line in '# note' '    # 30-c.sh \\' '' '    '; do
        reg_all "[$line] inside the list" "{ print } $add /10-a/{ print \"$line\" }"
        reg_all "[$line] before the first entry" "{ print } $add /source_/{ print \"$line\" }"
        reg_all "[$line] before the last entry" "{ print } $add /20-b/{ print \"$line\" }"
        reg_all "[$line] after an entry added mid-list" "{ print } $add /20-b/{ print \"    30-c.sh \\\\\"; print \"$line\" }"
        reg_all "[$line] on line 1" "NR == 1 { print \"$line\" } { print } $add"
    done
    # Bash reads a leading form feed, vertical tab or CR as part of a command name.
    for line in '\f# x; echo ran' '\v# x' '\r# x' '\f'; do
        reg_all "[$line] outside the list" "{ print } $add /generate_report/{ print \"$line\" }"
    done
    reg_edit "{ print } $add /generate_report/{ print \"\\t# tabbed\" }"
    assert_contains "$(reg_select)" "SEL:40-d.sh|" "control: a tab-indented comment there is ignored"
}

test_removed_or_changed_comment_forces_all() {
    local add='/test_b /{ print "run_fragment_test test_d \"d\"" }'
    reg_all "a removed comment" "!/^# section/; $add"
    reg_all "a removed blank line" "NF; $add"
    reg_all "a reworded comment" "{ sub(/^# section/, \"# other\"); print } $add"
    reg_all "a moved comment" "/^# section/{ next } { print } $add /generate_report/{ print \"# section\" }"
}

test_unowned_registration_forces_all() {
    reg_edit '{ print } /test_b /{ print "run_fragment_test test_zz \"z\"" }'
    assert_all "$(reg_select)" "test_zz belongs to no declared fragment" "a test no fragment defines"
    reg_edit '{ print } /20-b/{ print "    99-new.sh \\" }'
    assert_all "$(reg_select)" "99-new.sh belongs to no declared fragment" "an entry outside the declared list"
}

test_no_base_or_diff_forces_all() {
    reg_edit '{ print } /test_b /{ print "run_fragment_test test_d \"d\"" }'
    assert_contains "$(reg_select)" "SEL:40-d.sh|" "control: this edit narrows when the base is there"
    assert_all "$(REG_FROM="" reg_select)" "no base commit" "no base"
    assert_all "$(REG_FROM="--output=x" reg_select)" "no base commit" "a base that is not a SHA"
    assert_all "$(REG_FROM=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef reg_select)" \
        "is unreadable" "a base this checkout does not have"
}

# The user's git config must not change the format the parser reads.
test_diff_ignores_user_config() {
    local out
    # Two hunks a few lines apart, which diff.interHunkContext would fuse.
    reg_edit '{ print } /20-b/{ print "    30-c.sh \\" } /test_b /{ print "run_fragment_test test_d \"d\"" }'
    git -C "${FX:?}" config diff.interHunkContext 10
    git -C "${FX:?}" config diff.context 5
    git -C "${FX:?}" config color.ui always
    git -C "${FX:?}" config diff.external false
    out="$(reg_select)"
    git -C "${FX:?}" config --unset color.ui
    git -C "${FX:?}" config --unset diff.external
    git -C "${FX:?}" config --unset diff.interHunkContext
    git -C "${FX:?}" config --unset diff.context
    assert_contains "$out" "SEL:30-c.sh 40-d.sh|" "forced colour, an external diff tool and wider context change nothing"
}

# The cases above use a synthetic entry point. If the real one's lines drift from
# the forms the parser reads, every push runs every fragment and nothing says so.
test_parser_reads_the_real_entry_point() {
    local real="$SCRIPT_DIR/validate-golem-scripts.sh" added names want rc=0
    added="$(command awk '/^[[:space:]]*run_fragment_test / || /^[[:space:]]+[^[:space:]]+\.sh( \\)?$/ { print "+" $0 }' "$real")"
    want="$(command awk 'END { print NR }' <<<"$added")"
    names="$(command printf '@@\n%s\n' "$added" | (
        # shellcheck source=tests/lib/fragment-select.sh
        . "$SELECT_LIB"
        _frag_registration_names "$real"
    ))" || rc=$?
    assert_equals "0" "$rc" "every registration and list entry in the real entry point is a form the parser reads"
    assert_equals "$want" "$(command awk 'END { print NR }' <<<"$names")" "and each yields a name"
    # The filter above drops a list entry written another way, so count those apart.
    assert_equals "$(command find "$SCRIPT_DIR/golem-scripts" -name '*.sh' | command awk 'END { print NR }')" \
        "$(command awk '$1 == "file" { n++ } END { print n + 0 }' <<<"$names")" "one of them per fragment on disk"
    assert_true "[ '$want' -gt 100 ]" "the real entry point was read (non-vacuity): $want lines"
}

# An added comment is judged by the line before it alone. That is sound only while the
# real entry point has no heredoc or multi-line string, where such a line is data. So
# add both kinds at every accepted position: bash must still parse the same program.
test_ignored_lines_are_inert_in_the_real_entry_point() {
    local real="$SCRIPT_DIR/validate-golem-scripts.sh" padded="$SANDBOX/padded.sh" before after
    command awk '{ print } !/\\$/ { print "# added"; print "" }' "$real" >"$padded"
    before="$(parsed_program "$real")"
    after="$(parsed_program "$padded")"
    assert_contains "$before" "120-watch-deleted-dir.sh" "the real entry point was parsed (non-vacuity)"
    assert_true "[ $(command awk 'END { print NR }' "$padded") -gt 2000 ]" "and the copy was padded"
    assert_equals "$(command cksum <<<"$before")" "$(command cksum <<<"$after")" \
        "a comment and a blank line at every accepted position change nothing bash runs"
    command printf '%s\n' 'cat <<X' 'a' 'X' >"$SANDBOX/doc.sh"
    command printf '%s\n' 'cat <<X' '# added' 'a' 'X' >"$SANDBOX/doc2.sh"
    assert_true "[ '$(parsed_program "$SANDBOX/doc.sh" | command cksum)' != '$(parsed_program "$SANDBOX/doc2.sh" | command cksum)' ]" \
        "control: a comment inside a heredoc does change the parse"
}

# parsed_program <file> — bash's own rendering of the file, parsed but never run.
parsed_program() {
    # Piped, because the padded file is too long for one argument.
    {
        command printf 'parsed() {\n'
        command cat "$1"
        command printf '}\ndeclare -f parsed\n'
    } | bash
}

# --- The dispatch filter in fragments.sh -------------------------------------

test_run_fragment_test_filters_and_notes_once() {
    local out
    out="$(
        run_test() { command printf 'RAN:%s\n' "$1"; }
        # shellcheck source=tests/lib/fragments.sh
        . "$FRAGMENTS_LIB"
        _FRAG_OWNERS="test_a	10-a.sh
test_b	20-b.sh
test_b2	20-b.sh
"
        _FRAG_SELECTED="10-a.sh"
        run_fragment_test test_a "a"
        run_fragment_test test_b "b"
        run_fragment_test test_b2 "b2"
        run_fragment_test test_unowned "no owner"
    )"
    assert_contains "$out" "RAN:test_a" "a selected fragment's test is dispatched"
    assert_not_contains "$out" "RAN:test_b" "an unselected fragment's tests are not"
    assert_contains "$out" "RAN:test_unowned" "a test with no owning fragment always runs"
    assert_equals "1" "$(command printf '%s\n' "$out" | command grep -c '^\[narrowed fragment\] 20-b.sh')" \
        "the narrowed note is printed once per fragment, not once per test"
    assert_not_contains "$out" "[NARROWED]" "and never with run-all's stage prefix, which its summary counts"
}

test_run_fragment_test_unfiltered_by_default() {
    local out
    out="$(
        run_test() { command printf 'RAN:%s\n' "$1"; }
        . "$FRAGMENTS_LIB"
        _FRAG_OWNERS="test_a	10-a.sh
test_b	20-b.sh
"
        run_fragment_test test_a "a"
        run_fragment_test test_b "b"
    )"
    assert_contains "$out" "RAN:test_a" "no selection: test_a runs"
    assert_contains "$out" "RAN:test_b" "no selection: test_b runs"
    assert_not_contains "$out" "narrowed fragment" "no selection: nothing is noted"
}

# --- Fragments and tests with no owner (#1776) --------------------------------

# strict_source <frag-dir> <file> [<command>]: source_fragments in a fresh shell
# under the split suites' own `set -euo pipefail`, then run <command>.
strict_source() {
    bash -c 'set -euo pipefail
        run_test() { printf "RAN:%s\n" "$1"; }
        . "$1"
        source_fragments "$2" "$3"
        eval "${4:-:}"
        printf "REACHED\n"' _ "$FRAGMENTS_LIB" "$@" 2>&1
}

test_testless_fragment_fails_by_name() {
    local dir="$SANDBOX/testless" out rc=0
    command mkdir -p "$dir"
    command printf '%s\n' 'helper() { :; }' >"$dir/10-helper.sh"
    out="$(strict_source "$dir" 10-helper.sh)" || rc=$?
    assert_exit 1 "$rc" "a fragment with no test_* function fails the suite"
    assert_contains "$out" "FATAL: fragment defines no test" "and says why"
    assert_contains "$out" "$dir/10-helper.sh" "and names the fragment"
    assert_not_contains "$out" "REACHED" "and the suite stops there"
}

test_unowned_test_dispatches_under_errexit() {
    local dir="$SANDBOX/owned" out rc=0
    command mkdir -p "$dir"
    command printf '%s\n' 'test_a() { :; }' >"$dir/10-a.sh"
    out="$(strict_source "$dir" 10-a.sh 'run_fragment_test test_from_entry "x"')" || rc=$?
    assert_exit 0 "$rc" "a test the entry point defines does not end the suite"
    assert_contains "$out" "RAN:test_from_entry" "it falls back to plain run_test"
    assert_contains "$out" "REACHED" "and the suite carries on"
}

# --- Real tree ---------------------------------------------------------------

real_select() { # <changed path> — select over the real golem-scripts suite
    local list="$SANDBOX/real.$RANDOM"
    command printf '%s\n' "$1" >"$list"
    (
        . "$SELECT_LIB"
        _FRAG_DIR="$SCRIPT_DIR/golem-scripts"
        _FRAG_DECLARED="$(command find "$_FRAG_DIR" -maxdepth 1 -name '*.sh' | command sed 's|.*/||' | LC_ALL=C command sort)"
        PREPUSH_CHANGED_FILES="$list" select_fragments "$REPO_ROOT" "$GOLEM_SUITE" \
            "$REPO_ROOT/plugins/workflow/scripts" "$SCRIPT_DIR/lib/golem-sandbox.sh" >/dev/null
        command printf '%s\n' "$_FRAG_SELECTED"
    )
}

test_real_launch_push_selects_launch_fragments() {
    local sel
    sel="$(real_select plugins/workflow/scripts/golem-launch.sh)"
    assert_not_empty "$sel" "a golem-launch.sh push narrows (not ALL)"
    assert_contains "$sel" "10-launch.sh" "it selects the launch fragment"
    assert_contains "$sel" "12-launch-auth.sh" "and the launch-auth fragment"
    assert_not_contains "$sel" "95-work-registry.sh" "and not the unrelated work-registry fragment"
}

test_real_config_push_reaches_its_sourcers() {
    local sel
    sel="$(real_select plugins/workflow/scripts/golem-auth.sh)"
    assert_contains "$sel" "12-launch-auth.sh" \
        "golem-auth.sh (sourced by golem-launch.sh) selects the launch-auth fragment"
    assert_contains "$sel" "10-launch.sh" "and, through its sourcer, the launch fragment"
}

test_real_narrowed_run_dispatches_one_fragment() {
    local list="$SANDBOX/real-run" out rc=0
    command printf '%s\n' tests/golem-scripts/105-collision-guard-contract.sh >"$list"
    out="$(PREPUSH_CHANGED_FILES="$list" bash "$GOLEM_SUITE" 2>&1)" || rc=$?
    assert_exit 0 "$rc" "a narrowed real run passes"
    assert_contains "$out" "running 1 of " "it reports the narrowing"
    assert_contains "$out" "[narrowed fragment] 10-launch.sh" "and names what it skipped"
    assert_contains "$out" "fragment wiring: every golem-scripts/*.sh is sourced" \
        "the manifest wiring guard still runs on a narrowed run"
}

run_test test_alias_selects_its_fragment "mapping: an entry-point alias maps a script to its fragment"
run_test test_alias_is_word_bounded "mapping: an alias token is word-bounded (\$WORK is not \$WORKDIR)"
run_test test_shared_lib_helper_is_followed "mapping: a shared-lib helper that drives the script selects its callers, transitively"
run_test test_sourcing_closure_is_followed "mapping: a sourced script selects its sourcers' fragments"
run_test test_sourcing_closure_is_transitive "mapping: the sourcing closure is transitive (two hops)"
run_test test_fragment_file_selects_itself "mapping: an edited fragment selects itself"
run_test test_union_over_paths "mapping: several paths select the union"
run_test test_fragment_comment_is_not_a_dependency "mapping: a fragment comment is not a dependency"
run_test test_lib_comment_does_not_force_all "mapping: a shared-lib comment is not a dependency"
run_test test_top_level_lib_line_forces_all "fail-toward-all: a top-level shared-lib line"
run_test test_entry_only_name_forces_all "fail-toward-all: named by the entry point but no fragment"
run_test test_shared_plumbing_forces_all "fail-toward-all: tests/lib/** or the entry point itself"
run_test test_undeclared_fragment_forces_all "fail-toward-all: an undeclared fragment"
run_test test_unsafe_path_characters_force_all "fail-toward-all: a path the token escaper cannot trust"
run_test test_matcher_error_is_not_no_match "fail-toward-all: a matcher error is not a no-match"
run_test test_transitive_matcher_error_without_caller_pipefail "fail-toward-all: a transitive-phase matcher error needs no caller pipefail"
run_test test_unreadable_file_is_not_no_match "fail-toward-all: an unreadable file is not a no-match"
run_test test_matcher_error_reaches_select_fragments "fail-toward-all: a matcher error inside select_fragments selects ALL"
run_test test_never_runs_zero "fail-toward-all: an empty selection never runs zero"
run_test test_unset_or_unreadable_list "inactive unless PREPUSH_CHANGED_FILES is set and readable"
run_test test_added_registration_selects_its_owner "entry point: an added registration selects its fragment (#1875)"
run_test test_added_list_entry_selects_that_fragment "entry point: an added fragment-list entry selects that fragment (#1875)"
run_test test_any_other_entry_edit_forces_all "fail-toward-all: any other entry-point edit (#1875)"
run_test test_added_comment_or_blank_is_ignored "entry point: an added comment or blank line outside the list is ignored (#1880)"
run_test test_misplaced_comment_or_blank_forces_all "fail-toward-all: a comment or blank line inside the list or on line 1 (#1880)"
run_test test_removed_or_changed_comment_forces_all "fail-toward-all: a removed, reworded or moved comment (#1880)"
run_test test_unowned_registration_forces_all "fail-toward-all: a registration no declared fragment owns (#1875)"
run_test test_no_base_or_diff_forces_all "fail-toward-all: no base commit, or an unreadable diff (#1875)"
run_test test_diff_ignores_user_config "entry point: the user's git config does not change the verdict (#1875)"
run_test test_parser_reads_the_real_entry_point "entry point: the parser reads every line form of the real one (#1875)"
run_test test_ignored_lines_are_inert_in_the_real_entry_point "entry point: ignored lines are inert at every accepted position of the real one (#1880)"
run_test test_run_fragment_test_filters_and_notes_once "dispatch: run_fragment_test skips unselected fragments, notes each once"
run_test test_run_fragment_test_unfiltered_by_default "dispatch: no selection dispatches everything"
run_test test_testless_fragment_fails_by_name "source_fragments: a fragment with no test fails by name under set -euo pipefail (#1776)"
run_test test_unowned_test_dispatches_under_errexit "dispatch: an unowned test falls back to run_test under set -euo pipefail (#1776)"
run_test test_real_launch_push_selects_launch_fragments "real tree: a golem-launch.sh push selects the launch fragments only"
run_test test_real_config_push_reaches_its_sourcers "real tree: a sourced helper reaches its sourcer's fragments"
run_test test_real_narrowed_run_dispatches_one_fragment "real tree: a narrowed run dispatches one fragment and still checks wiring"

generate_report
