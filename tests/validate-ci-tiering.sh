#!/usr/bin/env bash
# ci-tiering.sh (#1388): the one reader of a repo's CI-tiering settings.
#
# Its callers decide what may merge, so the cases pin what each source yields, that
# librarian.toml wins per key, and that a source it cannot use is never "not tiered".
# Each case that reads a librarian.toml runs with both loader runtimes.
#
# Pure bash + git. bash-3.2 / BSD clean.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CT="$REPO_ROOT/plugins/workflow/scripts/ci-tiering.sh"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
SCRIPT_DIR="$REPO_ROOT/plugins/workflow/scripts"
# shellcheck source=plugins/workflow/scripts/ci-wait-platform.sh
source "$REPO_ROOT/plugins/workflow/scripts/ci-wait-platform.sh"

test_suite "ci-tiering.sh (#1388)"

WORK="$(command mktemp -d)"
trap 'command rm -rf "${WORK:?}"' EXIT
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY)
g() {
    command env "${GIT_SCRUB[@]/#/-u}" git -C "${R:?}" -c user.name=t -c user.email=t@t \
        -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

# fresh — an empty repo R, and a config directory H without a librarian.toml.
N=0
fresh() {
    N=$((N + 1))
    R="$WORK/$N/repo"
    H="$WORK/$N/home"
    command mkdir -p "$R/.claude" "$H"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q -b main "$R"
}
toml() { command printf 'schema_version = 1\n%b' "$1" >"$R/librarian.toml"; }
yaml() { command printf '%b' "$1" >"$R/.claude/ci-tiering.yml"; }
# commit — commits the tree, and leaves a checkout without any settings.
commit() {
    g add -A
    g commit -q --allow-empty -m x
    SHA="$(g rev-parse HEAD)"
    command rm -f "$R/librarian.toml" "$R/.claude/ci-tiering.yml"
}
# run FORCE_BASH ARGS… — sets RC, OUT and ERR.
run() {
    local force="$1"
    shift
    RC=0
    OUT="$(cd "$R" && command env "${GIT_SCRUB[@]/#/-u}" CLAUDE_CONFIG_DIR="$H" PATTERNS_FORCE_BASH="$force" \
        "$CT" "$@" 2>"$WORK/err")" || RC=$?
    ERR="$(command cat "$WORK/err")"
}
value() { yaml_scalar "$1" /dev/stdin <<<"$OUT" || command printf 'ABSENT'; }
# both CHECK — run CHECK on the committed tree and on the same files in a checkout.
both() {
    local force
    commit
    for force in 1 0; do
        run "$force" --ref "$SHA"
        "$1" "--ref, force=$force"
    done
    g reset -q --hard
    for force in 1 0; do
        run "$force" --checkout "$R"
        "$1" "--checkout, force=$force"
    done
}

check_untiered() { assert_equals "0::" "$RC:$OUT:$ERR" "$1: no settings, no output"; }
test_untiered() {
    fresh
    both check_untiered
    fresh
    toml '[golem]\nlevel = 2\n[ci_tiering]\n'
    both check_untiered
}

check_yaml() {
    assert_exit 0 "$RC" "$1: exit code"
    assert_equals "# tiering: .claude/ci-tiering.yml" "${OUT%%$'\n'*}" "$1: the source is named"
    assert_equals "Tier gate" "$(value merge_gate_check)" "$1: the value"
    assert_contains "$ERR" ".claude/ci-tiering.yml is deprecated; move its settings to the [ci_tiering] table of librarian.toml" "$1: the notice"
}
test_yaml_only() {
    fresh
    yaml 'merge_gate_check: Tier gate  # red when narrowed\n'
    both check_yaml
    run 1 --checkout "$R" --quiet
    assert_equals "0:" "$RC:$ERR" "--quiet drops the notice"
    fresh
    yaml ''
    commit
    run 1 --ref "$SHA"
    assert_equals "0:# tiering: .claude/ci-tiering.yml" "$RC:$OUT" "an empty YAML file is still tiered"
}

check_toml() {
    assert_equals "0:" "$RC:$ERR" "$1: read, and no notice"
    assert_equals "# tiering: librarian.toml" "${OUT%%$'\n'*}" "$1: the source is named"
    assert_equals "Gate #1" "$(value merge_gate_check)" "$1: a value with a #"
    assert_equals 'a "b"' "$(value auto_retry_job)" "$1: a value with double quotes"
    assert_equals "2" "$(value auto_retry_max_attempts)" "$1: an integer"
    assert_equals "ABSENT" "$(value full_run_workflow)" "$1: a key that is not set"
}
test_toml_only() {
    fresh
    toml "[ci_tiering]\nmerge_gate_check = \"Gate #1\"\nauto_retry_job = 'a \"b\"'\nauto_retry_max_attempts = 2\n"
    both check_toml
}

check_both() {
    assert_exit 0 "$RC" "$1: exit code"
    assert_equals "New gate" "$(value merge_gate_check)" "$1: librarian.toml wins"
    assert_equals "full.yml" "$(value full_run_workflow)" "$1: the YAML file supplies the rest"
    assert_contains "$ERR" "is deprecated" "$1: the notice"
}
test_toml_wins_per_key() {
    fresh
    toml '[ci_tiering]\nmerge_gate_check = "New gate"\n'
    yaml 'merge_gate_check: Old gate\nfull_run_workflow: full.yml\n'
    both check_both
}

check_unusable() {
    assert_exit 4 "$RC" "$1: exit 4"
    assert_equals "" "$OUT" "$1: nothing that reads as settings"
    assert_contains "$ERR" "cannot tell how the repo tiers its CI" "$1: says so"
}
test_an_unusable_file_is_not_untiered() {
    local body
    for body in '[ci_tiering]\nmerge_gate = "x"\n' 'garbage\n' '[ci_tiering]\nauto_retry_max_attempts = "2"\n'; do
        fresh
        toml "$body"
        yaml 'merge_gate_check: Tier gate\n'
        both check_unusable
    done
    fresh
    toml "[ci_tiering]\nauto_retry_job = \"it's\"\n"
    commit
    command printf 'garbage\n' >"$H/librarian.toml"
    run 1 --ref "$SHA"
    check_unusable "a broken system-level file"
}

test_an_unusable_yaml_file_is_not_untiered() {
    local target
    command printf 'merge_gate_check: not a setting\n' >"$WORK/private"
    for target in /dev/null "$WORK/none" "$WORK/private"; do
        fresh
        command ln -s "$target" "$R/.claude/ci-tiering.yml"
        run 1 --checkout "$R"
        assert_equals "4:" "$RC:$OUT" "a link to $target"
    done
    fresh
    command mkdir "$R/.claude/ci-tiering.yml"
    run 1 --checkout "$R"
    assert_equals "4:" "$RC:$OUT" "a directory in its place"
}

test_both_kinds_of_quote_are_refused() {
    fresh
    command printf 'schema_version = 1\n[ci_tiering]\nauto_retry_job = "it'"'"'s \\"x\\""\n' >"$R/librarian.toml"
    run 0 --checkout "$R"
    # The bash loader refuses the escape itself, so either way it is exit 4.
    assert_equals "4:" "$RC:$OUT" "a value that no quoted line can hold"
    if python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        assert_contains "$ERR" "must not contain both kinds of quote" "and the reason is named"
    fi
}

check_single_quote() {
    check_unusable "$1"
    assert_contains "$ERR" "must not contain a quote" "$1: for the quote"
}
# The skills put the gate's name in a command line. Single quotes are the first guard (#1954).
test_a_gate_name_cannot_carry_a_command() {
    local bad
    # shellcheck disable=SC2016  # the text is the point
    for bad in 'Gate $(id)' 'Gate `id`' 'Gate \\ x' 'Gate "x'; do
        fresh
        yaml "merge_gate_check: $bad\n"
        both check_unusable
        fresh
        toml "[ci_tiering]\nmerge_gate_check = '$bad'\n"
        both check_unusable
    done
    # A single quote would end the string that the recipes put the name in.
    fresh
    yaml "merge_gate_check: x'; id; '\n"
    both check_single_quote
    fresh
    toml "[ci_tiering]\nmerge_gate_check = \"it's\"\n"
    both check_single_quote
    fresh
    toml "[ci_tiering]\nauto_retry_job = \"Job #1 it's\"\n"
    run 1 --checkout "$R"
    assert_equals "0:Job #1 it's" "$RC:$(value auto_retry_job)" "another key may hold one"
    fresh
    yaml 'merge_gate_check: Gate \033[2J\n'
    both check_unusable
    # Not a key that yaml_scalar reads, but an agent might.
    # shellcheck disable=SC2016
    for bad in '  merge_gate_check: "$(id)"' '"merge_gate_check": Gate' 'merge_gate_check : Gate' 'a: 1\rmerge_gate_check: Gate'; do
        fresh
        yaml "$bad\nmerge_gate_check: Gate\n"
        both check_unusable
    done
    fresh
    yaml '  # merge_gate_check: old\n# merge_gate_check: older\nfull_run_workflow: ci.yml # not merge_gate_check\n'
    run 1 --checkout "$R"
    assert_equals "0:ci.yml" "$RC:$(value full_run_workflow)" "a comment may name the key"
    fresh
    # shellcheck disable=SC2016
    yaml 'merge_gate_check: "Gate (1) & more"  # not `this`\nauto_retry_job: a $x\n'
    run 1 --checkout "$R"
    assert_equals "0:Gate (1) & more" "$RC:$(value merge_gate_check)" "a comment and another key do not count"
}

test_refs() {
    fresh
    toml '[ci_tiering]\nfull_run_workflow = "base.yml"\n'
    commit
    g update-ref refs/remotes/origin/main "$SHA"
    toml '[ci_tiering]\nfull_run_workflow = "head.yml"\n'
    commit
    g update-ref refs/heads/origin/main "$SHA"
    g tag origin/main "$SHA"
    command mkdir -p "$R/sub"
    R="$R/sub" run 1 --ref origin/main
    assert_equals "base.yml" "$(value full_run_workflow)" "a branch and a tag do not shadow the remote ref, from a subdirectory"
    g update-ref refs/tags/refs/remotes/origin/gone "$SHA"
    run 1 --ref origin/gone
    assert_equals "3:" "$RC:$OUT" "a tag with the ref's full name does not stand in for it"
    run 1 --ref origin/typo
    assert_equals "3:" "$RC:$OUT" "a ref this clone cannot read is exit 3"
    assert_contains "$ERR" "cannot read origin/typo" "and is named"
}

# A config directory that is a repo has one librarian.toml, the host's own.
test_the_hosts_own_file_is_not_a_repos() {
    fresh
    toml '[worktree]\ndir = "wt"\n'
    commit
    g reset -q --hard
    H="$R"
    run 1 --ref "$SHA"
    check_untiered "--ref"
    run 1 --checkout "$R"
    check_untiered "--checkout"
    # It may not hold a repo's key, and one that does is an error, never "untiered".
    fresh
    toml '[ci_tiering]\nmerge_gate_check = "Gate"\n'
    commit
    g reset -q --hard
    H="$R"
    run 1 --ref "$SHA"
    assert_equals "4:" "$RC:$OUT" "a repo's key in the host's file"
    assert_contains "$ERR" "this host's own settings file" "and says why"
}

# A PR's checkout can hold a symlink to the host's file. It must not hide the base's.
test_a_symlink_to_the_hosts_file_hides_nothing() {
    local force
    fresh
    toml '[ci_tiering]\nmerge_gate_check = "Base gate"\n'
    commit
    command printf 'schema_version = 1\n' >"$H/librarian.toml"
    command ln -s "$H/librarian.toml" "$R/librarian.toml"
    for force in 1 0; do
        run "$force" --ref "$SHA"
        assert_equals "0:Base gate" "$RC:$(value merge_gate_check)" "the base is still read, force=$force"
    done
    commit
    run 1 --ref "$SHA"
    check_unusable "a commit whose librarian.toml is a symlink"
}

# .claude itself as a link, as ci-wait's 55-base-config.sh tests it in full.
test_a_linked_claude_directory() {
    fresh
    command rmdir "$R/.claude"
    command mkdir "$R/cfg"
    command printf 'merge_gate_check: Tier gate\n' >"$R/cfg/ci-tiering.yml"
    command ln -s cfg "$R/.claude"
    g add -A
    g commit -q -m x
    run 1 --ref HEAD
    check_yaml "a link inside the repo"
    command mv "$R/cfg" "$WORK/$N/cfg"
    command ln -sfn "$WORK/$N/cfg" "$R/.claude"
    g add -A
    g commit -q -m x
    run 1 --ref HEAD
    check_unusable "a link out of the repo"
    assert_contains "$ERR" "put a librarian.toml on that branch" "and says what to do"
    toml '[ci_tiering]\nmerge_gate_check = "New gate"\n'
    g add -A
    g commit -q -m x
    run 1 --ref HEAD
    assert_equals "0:New gate" "$RC:$(value merge_gate_check)" "beside a librarian.toml, that is used"
    assert_contains "$ERR" "only librarian.toml is used" "with a notice"
    run 1 --ref HEAD --quiet
    assert_equals "0:" "$RC:$ERR" "that --quiet drops"
}

check_hidden() {
    assert_equals "4:" "$RC:$OUT" "$1: exit 4"
    assert_contains "$ERR" "rename it to librarian.toml" "$1: says what to do"
}
test_the_hidden_name_is_refused() {
    fresh
    command printf 'schema_version = 1\n[ci_tiering]\nmerge_gate_check = "Gate"\n' >"$R/.librarian.toml"
    both check_hidden
}

test_usage() {
    local args
    fresh
    for args in "" "--ref" "--checkout" "--ref a --checkout b" "--ref -x" "--bogus"; do
        # shellcheck disable=SC2086  # split on purpose
        run 1 $args
        assert_exit 2 "$RC" "usage error: '$args'"
    done
    run 1 --ref ""
    assert_exit 2 "$RC" "an empty ref is a failed substitution"
    run 1 --checkout "$R/none"
    assert_exit 4 "$RC" "a checkout that is not there"
}

run_test test_untiered "a repo without settings"
run_test test_yaml_only "the YAML file alone, with its notice"
run_test test_toml_only "librarian.toml alone"
run_test test_toml_wins_per_key "both: librarian.toml wins for each key it sets"
run_test test_an_unusable_file_is_not_untiered "an unusable file is exit 4"
run_test test_an_unusable_yaml_file_is_not_untiered "nor is an unusable YAML file"
run_test test_both_kinds_of_quote_are_refused "a value with both kinds of quote"
run_test test_a_gate_name_cannot_carry_a_command "a gate name that a shell would expand"
run_test test_refs "which commit --ref reads"
run_test test_the_hosts_own_file_is_not_a_repos "a config directory that is a repo"
run_test test_a_symlink_to_the_hosts_file_hides_nothing "a checkout that links to the host's file"
run_test test_a_linked_claude_directory "a .claude that is a link"
run_test test_the_hidden_name_is_refused ".librarian.toml is refused, never untiered"
run_test test_usage "usage errors"

generate_report
