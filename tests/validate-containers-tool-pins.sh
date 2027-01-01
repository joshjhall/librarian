#!/usr/bin/env bash
# Behavior gate for tests/lint-containers-tool-pins.sh and
# tests/lint-devcontainer-tool-args.sh — every arm, against a
# throwaway superproject + containers repo, so the gate is proven to FIRE and not
# only to pass on today's tree. Each case is built on the arm that disagrees when
# its logic is removed:
#
#   pins agree                      -> 0   (the control)
#   template drifts from containers -> 1, naming both values
#   containers pins a tool twice    -> 1   (the image's version is undefined)
#   containers lib/ parses 0 pins   -> 1   (the floor, not a vacuous pass)
#   template parses 0 core pins     -> 1   (the template-side floor)
#   ruff/uv pin unparseable         -> 1   (the python-pin floor)
#   no tool matches (mapping broke) -> 1   (everything "unpinned" must not pass)
#   recorded commit not available   -> 77, never 0
#   HEAD has no containers gitlink  -> 1
#   a git call fails                -> 1, naming the command, status and message
#   build arg pins past the default -> 0   (the image installs the arg)
#   build arg differs from the pin  -> 1
#   Dockerfile lacks the ARG        -> 1   (Docker would ignore the build arg)
#   CI-only containers default      -> 0   (shellcheck is not in the image)
#   exempt tool gains an ARG        -> 1   (the exemption is stale)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

GATE="$SCRIPT_DIR/lint-containers-tool-pins.sh"
ARGS_GATE="$SCRIPT_DIR/lint-devcontainer-tool-args.sh"

test_suite "lint-containers-tool-pins fires on every arm"

WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

# Isolate from any ambient git state the caller runs under.
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR)
g() { /usr/bin/env "${GIT_SCRUB[@]/#/-u}" git -c user.email=t@t -c user.name=t "$@"; }

# make_case <varname> <containers-lib-body> <core-versions> [uv] [ruff]
# A superproject whose `containers` gitlink points at a commit in a sibling
# containers repo, exposed at <sp>/containers via symlink so `git -C` reaches it.
# Two globals, reset by each case that sets them: DOCKERFILE is the containers
# Dockerfile, BUILD_ARGS the lines under the compose file's build.args.
DOCKERFILE=""
BUILD_ARGS=""
make_case() {
    local __out="$1" lib="$2" core="$3" uv="${4:-0.13.7}" ruff="${5:-0.17.4}" _d _c _sp _sha
    _d="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    _c="$_d/containers-repo"
    _sp="$_d/sp"
    command mkdir -p "$_c/lib/features" "$_sp"
    g init -q "$_c"
    command printf '%b' "$lib" >"$_c/lib/features/tools.sh"
    command printf 'FROM x\n%b' "$DOCKERFILE" >"$_c/Dockerfile"
    g -C "${_c:?}" add -A && g -C "${_c:?}" commit -qm c
    _sha="$(g -C "${_c:?}" rev-parse HEAD)"
    g init -q "$_sp"
    local T="$_sp/plugins/dev-core/skills/repo-baseline/templates"
    command mkdir -p "$T/core" "$T/shell" "$T/python" "$_sp/.devcontainer"
    command printf 'services:\n  dev:\n    build:\n      args:\n        BASE_IMAGE: x\n%b    environment:\n      A: b\n' \
        "$BUILD_ARGS" >"$_sp/.devcontainer/docker-compose.yml"
    command printf '%b' "$core" >"$T/core/tools.versions"
    command printf '# shell slice\nshfmt=3.14.1\n' >"$T/shell/tools.versions"
    command printf 'required-version = "==%s"\n' "$uv" >"$T/python/uv.toml.tmpl"
    command printf 'required-version = "==%s"\n' "$ruff" >"$T/python/ruff.toml.tmpl"
    g -C "${_sp:?}" add -A
    g -C "${_sp:?}" update-index --add --cacheinfo "160000,$_sha,containers"
    g -C "${_sp:?}" commit -qm sp
    command ln -s "$_c" "$_sp/containers"
    printf -v "$__out" '%s' "$_sp"
}

LIB_OK='UV_VERSION="${UV_VERSION:-0.13.7}"\nTYPOS_VERSION="${TYPOS_VERSION:-1.52.0}"\nJUST_VERSION="${JUST_VERSION:-1.59.0}"\n'
CORE_OK='typos=1.52.0\njust=1.59.0\n'

OUT=""
RC=0
run_gate() {
    RC=0
    OUT="$(CONTAINERS_PINS_REPO_ROOT="$1" CONTAINERS_PINS_MIN_SHARED="${2:-2}" \
        bash "$GATE" 2>&1)" || RC=$?
}

test_agreeing_pins_pass() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    run_gate "$sp"
    assert_equals "0" "$RC" "agreeing pins pass (control)"
}

test_drift_fails_and_names_both_values() {
    local sp
    make_case sp "$LIB_OK" 'typos=1.51.1\njust=1.59.0\n'
    run_gate "$sp"
    assert_equals "1" "$RC" "template drift fails"
    assert_contains "$OUT" "typos: template 1.51.1" "the template value is named"
    assert_contains "$OUT" "1.52.0" "and the containers value"
}

test_python_pin_drift_fails() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK" 0.12.23
    run_gate "$sp"
    assert_equals "1" "$RC" "a uv required-version drift fails (the case that started this)"
}

test_duplicate_containers_default_fails() {
    local sp
    make_case sp "${LIB_OK}UV_VERSION=\"\${UV_VERSION:-0.13.6}\"\n" "$CORE_OK"
    run_gate "$sp"
    assert_equals "1" "$RC" "one tool with two containers defaults fails"
    assert_contains "$OUT" "ONE default version" "and says why"
}

test_unparseable_containers_lib_fails() {
    local sp
    make_case sp 'export UV=0.13.7\n' "$CORE_OK"
    run_gate "$sp"
    assert_equals "1" "$RC" "0 parsed containers pins fails rather than comparing nothing"
    assert_contains "$OUT" "parsed 0 version defaults" "and it is the containers floor that fired"
}

test_empty_template_fails() {
    local sp
    make_case sp "$LIB_OK" '# nothing pinned\n'
    # MIN_SHARED=0 so the template-side floor is the ONLY thing that can fail
    # this case; with the default the shared-count floor fires first and the
    # template floor could be deleted unnoticed (measured by mutation).
    run_gate "$sp" 0
    assert_equals "1" "$RC" "0 parsed template core pins fails rather than comparing nothing"
    assert_contains "$OUT" "parsed no tools.versions pins" "and it is the template floor that fired"
}

test_unparseable_python_pin_fails() {
    local sp t
    # BOTH halves of the python-pin floor: a deleted or typo'd uv arm must fail
    # just as surely as a ruff one.
    for t in ruff uv; do
        make_case sp "$LIB_OK" "$CORE_OK"
        command printf 'required-version="0.0.0"\n' \
            >"$sp/plugins/dev-core/skills/repo-baseline/templates/python/$t.toml.tmpl"
        run_gate "$sp" 0
        assert_equals "1" "$RC" "an unparseable $t required-version fails rather than being skipped"
        assert_contains "$OUT" "no $t required-version parsed" "and it is the $t floor that fired"
    done
}

# ruff is "not pinned by containers" in the real tree, so a fixture that never
# pins RUFF_VERSION would leave ruff drift unexercised forever.
test_ruff_drift_fails_when_containers_pins_it() {
    local sp
    make_case sp "${LIB_OK}RUFF_VERSION=\"\${RUFF_VERSION:-0.16.10}\"\n" "$CORE_OK"
    run_gate "$sp"
    assert_equals "1" "$RC" "ruff drift fails once containers pins ruff"
    assert_contains "$OUT" "ruff: template 0.17.4" "naming the template value"
}

test_no_shared_tools_fails() {
    local sp
    make_case sp 'OTHER_VERSION="${OTHER_VERSION:-1.0.0}"\n' 'typos=1.52.0\njust=1.59.0\n' 0.13.7
    run_gate "$sp" 2
    assert_equals "1" "$RC" "everything 'not pinned by containers' must not pass as agreement"
    assert_contains "$OUT" "matched a containers pin (got 0)" "and it is the shared-count floor that fired"
}

test_absent_commit_skips_with_77() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    g -C "${sp:?}" update-index --cacheinfo "160000,1111111111111111111111111111111111111111,containers"
    g -C "${sp:?}" commit -qm absent
    run_gate "$sp"
    assert_equals "77" "$RC" "an unavailable submodule commit is a skip (77), never a pass"
    assert_contains "$OUT" "not available locally (git submodule update --init containers)" "and says how to enable it"
}

test_absent_submodule_directory_skips_with_77() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    command rm "$sp/containers"
    run_gate "$sp"
    assert_equals "77" "$RC" "no containers directory at all is a skip: $OUT"
}

# An uninitialised submodule, as in CI: git finds the superproject from the empty
# directory, and the commit is absent there.
test_empty_submodule_directory_skips_with_77() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    command rm "$sp/containers"
    command mkdir "$sp/containers"
    run_gate "$sp"
    assert_equals "77" "$RC" "an empty containers directory is a skip: $OUT"
}

test_missing_gitlink_fails() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    g -C "${sp:?}" update-index --force-remove containers
    g -C "${sp:?}" commit -qm "no gitlink"
    run_gate "$sp"
    assert_equals "1" "$RC" "a HEAD with no containers gitlink fails"
    assert_contains "$OUT" "no containers gitlink in HEAD" "and says why"
}

# The git failures below are real ones, not a stubbed git (#1840).
# assert_git_failure <git subcommand> <git's own message> [status]
# The message must be text the echoed command line does not contain.
assert_git_failure() {
    assert_equals "1" "$RC" "a failing git $1 fails the gate: $OUT"
    assert_contains "$OUT" " $1 " "the message names git $1"
    assert_contains "$OUT" "failed with status ${3:-128}" "and its status"
    assert_contains "$OUT" "$2" "and carries git's own message"
}

test_ls_tree_failure_is_reported() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    # An unborn branch: HEAD resolves to nothing.
    g -C "${sp:?}" symbolic-ref HEAD refs/heads/unborn
    run_gate "$sp"
    assert_git_failure ls-tree "Not a valid object name HEAD"
}

test_cat_file_failure_is_not_a_skip() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    command rm "$sp/containers"
    command mkdir "$sp/containers"
    command printf 'gitdir: /nonexistent\n' >"$sp/containers/.git"
    run_gate "$sp"
    assert_git_failure cat-file "fatal: "
}

test_grep_failure_is_reported() {
    local sp tree
    make_case sp "$LIB_OK" "$CORE_OK"
    # The commit is present but its tree is not, so only git grep can fail.
    tree="$(g -C "$sp/containers" rev-parse 'HEAD^{tree}')"
    command rm -f "$sp/containers/.git/objects/${tree:0:2}/${tree:2}"
    run_gate "$sp"
    assert_git_failure grep "unable to read tree"
}

# git grep reads the other file, prints its matches and exits 0.
test_unreadable_blob_is_reported() {
    local sp sha blob
    make_case sp "$LIB_OK" "$CORE_OK"
    command printf 'OTHER_VERSION="${OTHER_VERSION:-1.0.0}"\n' >"$sp/containers/lib/other.sh"
    g -C "$sp/containers" add lib/other.sh
    g -C "$sp/containers" commit -qm "second lib file"
    sha="$(g -C "$sp/containers" rev-parse HEAD)"
    g -C "${sp:?}" update-index --cacheinfo "160000,$sha,containers"
    g -C "${sp:?}" commit -qm bump
    blob="$(g -C "$sp/containers" rev-parse HEAD:lib/other.sh)"
    command rm -f "$sp/containers/.git/objects/${blob:0:2}/${blob:2}"
    run_gate "$sp"
    assert_git_failure grep "unable to read $blob" 0
}

# git translates `error:`, which run_git matches. A wrapper records the locale of
# each git call, so this needs no translations installed. BASH_ENV is cleared
# because a profile it names could put the real git first on PATH again.
test_git_runs_in_a_fixed_locale() {
    local sp real bin
    make_case sp "$LIB_OK" "$CORE_OK"
    real="$(command -v git)"
    bin="$sp.bin"
    command mkdir "$bin"
    command printf '#!/usr/bin/env sh\nprintf "%%s\\n" "$LC_ALL" >>"%s/locales"\nexec "%s" "$@"\n' "$bin" "$real" >"$bin/git"
    command chmod +x "$bin/git"
    BASH_ENV="" LC_ALL=en_US.UTF-8 PATH="$bin:$PATH" run_gate "$sp"
    assert_equals "0" "$RC" "the wrapped git changes nothing: $OUT"
    assert_equals "C" "$(command sort -u "$bin/locales")" "every git call runs with LC_ALL=C"
}

# A git killed by a signal prints nothing, so only its status can fail the gate.
test_silent_git_failure_is_not_a_skip() {
    local sp real bin
    make_case sp "$LIB_OK" "$CORE_OK"
    real="$(command -v git)"
    bin="$sp.bin"
    command mkdir "$bin"
    command printf '#!/usr/bin/env sh\ncase " $* " in *" cat-file "*) exit 137 ;; esac\nexec "%s" "$@"\n' "$real" >"$bin/git"
    command chmod +x "$bin/git"
    BASH_ENV="" PATH="$bin:$PATH" run_gate "$sp"
    assert_equals "1" "$RC" "a git that dies silently fails the gate, not 77: $OUT"
    assert_contains "$OUT" "failed with status 137" "and its status is shown"
}

test_git_warning_is_shown_and_passes() {
    local sp
    make_case sp "$LIB_OK" "$CORE_OK"
    # A branch named HEAD makes git warn that the name is ambiguous.
    g -C "${sp:?}" update-ref refs/heads/HEAD HEAD
    run_gate "$sp"
    assert_equals "0" "$RC" "a git warning does not fail the gate: $OUT"
    assert_contains "$OUT" "warning: refname 'HEAD' is ambiguous" "and it is not hidden"
}

test_show_failure_is_reported() {
    local sp sha
    make_case sp "$LIB_OK" "$CORE_OK"
    g -C "$sp/containers" rm -q Dockerfile
    g -C "$sp/containers" commit -qm "no Dockerfile"
    sha="$(g -C "$sp/containers" rev-parse HEAD)"
    g -C "${sp:?}" update-index --cacheinfo "160000,$sha,containers"
    g -C "${sp:?}" commit -qm bump
    run_gate "$sp"
    assert_git_failure show "fatal: "
}

ARG_TYPOS='ARG TYPOS_VERSION=\n'

test_build_arg_overrides_the_default() {
    local sp DOCKERFILE="$ARG_TYPOS" BUILD_ARGS='        TYPOS_VERSION: "1.51.1"\n'
    make_case sp "$LIB_OK" 'typos=1.51.1\njust=1.59.0\n'
    run_gate "$sp"
    assert_equals "0" "$RC" "a pin the build arg passes agrees, whatever the containers default: $OUT"
}

test_build_arg_drift_fails() {
    local sp DOCKERFILE="$ARG_TYPOS" BUILD_ARGS='        TYPOS_VERSION: "1.51.1"\n'
    # The default equals the pin, so only reading the build arg can fail this.
    make_case sp "$LIB_OK" "$CORE_OK"
    run_gate "$sp"
    assert_equals "1" "$RC" "a build arg that differs from the pin fails"
    assert_contains "$OUT" "typos: template 1.52.0, build arg TYPOS_VERSION 1.51.1" "naming both values"
}

test_undeclared_build_arg_fails() {
    local sp BUILD_ARGS='        TYPOS_VERSION: "1.52.0"\n'
    make_case sp "$LIB_OK" "$CORE_OK"
    run_gate "$sp"
    assert_equals "1" "$RC" "a build arg the Dockerfile does not declare fails"
    assert_contains "$OUT" "TYPOS_VERSION is not declared by the Dockerfile" "and says why"
}

test_ci_only_containers_pin_is_ignored() {
    local sp
    make_case sp "${LIB_OK}SHELLCHECK_VERSION=\"\${SHELLCHECK_VERSION:-0.12.0}\"\n" "${CORE_OK}shellcheck=0.11.0\n"
    run_gate "$sp"
    assert_equals "0" "$RC" "a containers pin that never reaches the image is not drift: $OUT"
    assert_contains "$OUT" "(allowed): shellcheck" "and it is reported, not silent"
}

test_stale_exemption_fails() {
    local sp DOCKERFILE='ARG SHELLCHECK_VERSION=\n'
    make_case sp "$LIB_OK" "$CORE_OK"
    run_gate "$sp"
    assert_equals "1" "$RC" "an exempt tool that containers can now override fails"
    assert_contains "$OUT" "takes no version build arg" "and it is the exemption check that fired"
}

# --- lint-devcontainer-tool-args.sh ---------------------------------------
ARGS_OK='        # TYPOS_VERSION: "0.0.0"\n        TYPOS_VERSION: "1.52.0"\n        JUST_VERSION: 1.59.0 # note\n        SHFMT_VERSION: "3.14.1"\n        UV_VERSION: "0.13.7"\n'

# run_args_gate <build-args> [core-versions]
run_args_gate() {
    local sp BUILD_ARGS="$1"
    make_case sp "$LIB_OK" "${2-$CORE_OK}"
    RC=0
    OUT="$(CONTAINERS_PINS_REPO_ROOT="$sp" bash "$ARGS_GATE" 2>&1)" || RC=$?
}

test_args_gate_passes_when_equal() {
    run_args_gate "$ARGS_OK"
    assert_equals "0" "$RC" "equal build args pass, and ruff needs none: $OUT"
}

test_args_gate_fails_on_a_different_value() {
    run_args_gate "${ARGS_OK/1.52.0/1.52.2}"
    assert_equals "1" "$RC" "a build arg that differs from its pin fails"
    assert_contains "$OUT" "typos: pinned 1.52.0, build arg TYPOS_VERSION is 1.52.2" "naming both values"
}

test_args_gate_fails_on_a_missing_arg() {
    run_args_gate "$ARGS_OK" "${CORE_OK}dprint=0.65.0\n"
    assert_equals "1" "$RC" "a pin with no build arg fails"
    assert_contains "$OUT" "build arg DPRINT_VERSION is not set" "naming the missing arg"
}

test_args_gate_ignores_environment() {
    run_args_gate "${ARGS_OK/        TYPOS_VERSION: \"1.52.0\"\\n/}    environment:\n      TYPOS_VERSION: \"1.52.0\"\n"
    assert_equals "1" "$RC" "the same key under environment: is not a build arg"
    assert_contains "$OUT" "build arg TYPOS_VERSION is not set" "and it reads as missing"
}

test_args_gate_reads_past_blanks_and_outdented_comments() {
    run_args_gate "${ARGS_OK/        JUST_VERSION/\\n# note\\n        JUST_VERSION}"
    assert_equals "0" "$RC" "a blank line or a column-0 comment does not end build.args: $OUT"
}

test_args_gate_fails_on_a_duplicated_arg() {
    run_args_gate "$ARGS_OK        TYPOS_VERSION: \"1.52.2\"\n"
    assert_equals "1" "$RC" "a build arg set twice fails, even when the first value is the pin"
}

# One source at a time, with every other pin still equal to its build arg.
test_args_gate_fails_when_a_source_stops_parsing() {
    local sp src BUILD_ARGS="$ARGS_OK"
    for src in core/tools.versions shell/tools.versions python/ruff.toml.tmpl python/uv.toml.tmpl; do
        make_case sp "$LIB_OK" "$CORE_OK"
        command printf '# reworded\n' >"$sp/plugins/dev-core/skills/repo-baseline/templates/$src"
        RC=0
        OUT="$(CONTAINERS_PINS_REPO_ROOT="$sp" bash "$ARGS_GATE" 2>&1)" || RC=$?
        assert_equals "1" "$RC" "no pins in $src fails"
        assert_contains "$OUT" "$src" "and the message names $src"
    done
}

# The dropped row's build arg is wrong, and no other source goes empty.
test_args_gate_fails_on_one_unread_row() {
    run_args_gate "${ARGS_OK/1.52.0/1.52.2}" "${CORE_OK/typos=/ typos=}"
    assert_equals "1" "$RC" "an indented pin row fails rather than leaving the comparison"
    assert_contains "$OUT" "core/tools.versions:  typos=1.52.0" "and the message shows the row"
}

test_args_gate_passes_on_the_live_tree() {
    RC=0
    OUT="$(bash "$ARGS_GATE" 2>&1)" || RC=$?
    assert_equals "0" "$RC" "the live compose file passes every pin: $OUT"
}

# The live tree, so the suite also notices if the real pins drift — but only
# where the real submodule is present; elsewhere the gate's own 77 is expected.
test_live_tree_is_aligned_or_skips() {
    RC=0
    OUT="$(bash "$GATE" 2>&1)" || RC=$?
    case "$RC" in
        0 | 77) assert_true "true" "live tree: aligned (0) or submodule absent (77), got $RC" ;;
        *) assert_equals "0" "$RC" "live tree pins agree with the containers build" ;;
    esac
}

run_test test_agreeing_pins_pass "agreeing pins -> 0"
run_test test_drift_fails_and_names_both_values "core drift -> 1, both values named"
run_test test_python_pin_drift_fails "python required-version drift -> 1"
run_test test_duplicate_containers_default_fails "duplicate containers default -> 1"
run_test test_unparseable_containers_lib_fails "0 containers pins -> 1"
run_test test_empty_template_fails "0 template pins -> 1"
run_test test_unparseable_python_pin_fails "unparseable ruff or uv pin -> 1"
run_test test_ruff_drift_fails_when_containers_pins_it "ruff drift -> 1"
run_test test_no_shared_tools_fails "no tool matched -> 1"
run_test test_absent_commit_skips_with_77 "absent submodule commit -> 77"
run_test test_absent_submodule_directory_skips_with_77 "absent submodule directory -> 77"
run_test test_empty_submodule_directory_skips_with_77 "empty submodule directory -> 77"
run_test test_missing_gitlink_fails "no containers gitlink -> 1"
run_test test_ls_tree_failure_is_reported "git ls-tree fails -> 1, with git's message"
run_test test_cat_file_failure_is_not_a_skip "git cat-file fails -> 1, not 77"
run_test test_grep_failure_is_reported "git grep fails -> 1, with git's message"
run_test test_unreadable_blob_is_reported "git grep skips an unreadable file -> 1"
run_test test_git_runs_in_a_fixed_locale "every git call runs in the C locale"
run_test test_silent_git_failure_is_not_a_skip "git dies with no message -> 1, not 77"
run_test test_git_warning_is_shown_and_passes "git warning -> 0, and shown"
run_test test_show_failure_is_reported "git show fails -> 1, with git's message"
run_test test_build_arg_overrides_the_default "build arg equal to the pin -> 0"
run_test test_build_arg_drift_fails "build arg drift -> 1"
run_test test_undeclared_build_arg_fails "undeclared build arg -> 1"
run_test test_ci_only_containers_pin_is_ignored "CI-only containers pin -> 0"
run_test test_stale_exemption_fails "stale build-arg exemption -> 1"
run_test test_args_gate_passes_when_equal "args gate: equal -> 0"
run_test test_args_gate_fails_on_a_different_value "args gate: different -> 1"
run_test test_args_gate_fails_on_a_missing_arg "args gate: missing -> 1"
run_test test_args_gate_ignores_environment "args gate: environment key -> 1"
run_test test_args_gate_reads_past_blanks_and_outdented_comments "args gate: blank line + outdented comment -> 0"
run_test test_args_gate_fails_on_a_duplicated_arg "args gate: duplicated arg -> 1"
run_test test_args_gate_fails_when_a_source_stops_parsing "args gate: unparsed source -> 1"
run_test test_args_gate_fails_on_one_unread_row "args gate: one unread row -> 1"
run_test test_args_gate_passes_on_the_live_tree "args gate: live tree -> 0"
run_test test_live_tree_is_aligned_or_skips "live tree aligned or skipped"

generate_report
