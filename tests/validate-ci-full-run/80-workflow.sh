# shellcheck shell=bash
# Which workflow is the full run: read from the base's config, never from the
# PR's own copy (#1618).
#
# Sourced, not executed: dispatched by tests/validate-ci-full-run.sh, which
# defines $CFR and sources tests/lib/ci-full-run-sandbox.sh first.

# --- Which workflow is the full run (#1618) ----------------------------------------
# run_in_repo <head> [flag...] — like run_cfr, from the sandbox repo, with a
# green run on <head> so the listing call shows which workflow was asked for.
RUN_DIR="$SB/repo"
run_in_repo() {
    local h="$1"
    shift
    reset "[$(run_json 101 completed success pull_request 2026-12-07T10:00:00Z)]"
    command printf '%s\n' "$h" >"$SB/state/heads"
    view_json completed success 1 "$h" >"$SB/state/view.101"
    # NO_CI_YML: the repo has no such workflow, so gh cannot list its runs.
    [ -z "${NO_CI_YML:-}" ] || : >"$SB/state/fail.run-list"
    RC=0
    OUT="$(cd "$RUN_DIR" && command env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV CFR_SB="$SB/state" CFR_JQ="$JQ" \
        PATH="$STUB_BIN:$PATH" "$CFR" 7 --head "$h" --interval 0 "$@" 2>&1)" || RC=$?
}
asked_for() { command sed -n 's/^run list --workflow \(.*\) --commit .*/\1/p' "$SB/state/gh.log"; }

test_workflow_is_read_from_the_base_only() {
    need_jq || return 0
    local SHA none base head base_no_key
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    commit_config -
    none="$SHA"
    commit_config 'full_run_workflow: full_ci-v2.yaml  # the matrix'
    base="$SHA"
    commit_config 'full_run_workflow: trivial.yml'
    head="$SHA"
    run_in_repo "$head" --base "$base"
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "base and head both have it: the base's name"
    command mkdir "$SB/repo/sub"
    RUN_DIR="$SB/repo/sub"
    run_in_repo "$head" --base "$base"
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "the same from a subdirectory"
    RUN_DIR="$SB/repo"
    commit_config 'merge_gate_check: Merge gate'
    run_in_repo "$none" --base "$SHA"
    assert_equals "0 ci.yml" "$RC $(asked_for)" "a file without the key: the default"
    # The PR sets the key its base lacks (#1644): head and checkout both have it.
    base_no_key="$SHA"
    commit_config 'full_run_workflow: trivial.yml'
    run_in_repo "$SHA" --base "$base_no_key"
    assert_equals "0 ci.yml" "$RC $(asked_for)" "only the head and the checkout have the key: still the default"
    g update-ref refs/remotes/origin/main "$base"
    g update-ref refs/heads/origin/main "$head"
    g update-ref refs/tags/origin/main "$head"
    run_in_repo "$none" --base origin/main
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "a tag and a branch named origin/main do not shadow it"
    run_in_repo "$none" --workflow full_ci-v2.yaml
    assert_equals "0 full_ci-v2.yaml" "$RC $(asked_for)" "--workflow names it directly"
}

# The same rule for librarian.toml (#1388): the base's value, never the head's.
test_workflow_from_librarian_toml() {
    need_jq || return 0
    local SHA base head CLAUDE_CONFIG_DIR="$SB/no-config"
    export CLAUDE_CONFIG_DIR
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    command printf 'schema_version = 1\n[ci_tiering]\nfull_run_workflow = "full.yml"\n' >"$SB/repo/librarian.toml"
    commit_config -
    base="$SHA"
    command printf 'schema_version = 1\n[ci_tiering]\nfull_run_workflow = "trivial.yml"\n' >"$SB/repo/librarian.toml"
    commit_config 'full_run_workflow: trivial.yml'
    head="$SHA"
    run_in_repo "$head" --base "$base"
    assert_equals "0 full.yml" "$RC $(asked_for)" "the base's librarian.toml names the workflow"
    assert_not_contains "$OUT" "deprecated" "and it needs no notice"
    run_in_repo "$head" --base "$head"
    assert_contains "$OUT" ".claude/ci-tiering.yml is deprecated" "a base with the YAML file gets the notice"
    command printf 'schema_version = 1\n[ci_tiering]\nworkflow = "x.yml"\n' >"$SB/repo/librarian.toml"
    commit_config -
    base="$SHA"
    command printf 'schema_version = 1\n' >"$SB/repo/librarian.toml"
    run_in_repo "$head" --base "$base"
    assert_exit 3 "$RC" "a base whose file is unusable is exit 3, never ci.yml"
    assert_contains "$OUT" "unknown key: ci_tiering.workflow" "and says why"
    assert_equals "" "$(gh_log)" "before any gh call"
}

test_a_bad_configured_workflow_is_refused() {
    need_jq || return 0
    local SHA v
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    # shellcheck disable=SC2016  # the $( ) must stay literal
    for v in "x;touch $SB/pwned;.yml" '$(id).yml' "'; id; '.yml" ../x.yml ''; do
        commit_config "full_run_workflow: $v"
        run_in_repo "$SHA" --base "$SHA"
        assert_exit 2 "$RC" "refused: '$v'"
        assert_equals "" "$(gh_log)" "before any gh call: '$v'"
    done
    assert_true "[ ! -e '$SB/pwned' ]" "and nothing in it ran"
    for v in 'full_run_workflow : x.yml' '  full_run_workflow: x.yml' '"full_run_workflow": x.yml' $'\xef\xbb\xbffull_run_workflow: x.yml'; do
        commit_config "$v"
        run_in_repo "$SHA" --base "$SHA"
        assert_exit 2 "$RC" "a spelling the parser misses is not an absent key: '$v'"
        assert_contains "$OUT" "write full_run_workflow as a plain" "and says how to write it: '$v'"
        assert_equals "" "$(gh_log)" "before any gh call: '$v'"
    done
    for v in '# full_run_workflow: x.yml' '  # full_run_workflow: x.yml' 'merge_gate_check: Gate # not full_run_workflow'; do
        commit_config "$v"
        run_in_repo "$SHA" --base "$SHA"
        assert_equals "0 ci.yml" "$RC $(asked_for)" "a comment sets nothing: '$v'"
    done
    run_in_repo "$SHA" --base origin/typo
    assert_exit 3 "$RC" "a base this clone cannot read is exit 3, never the default"
    assert_contains "$OUT" "cannot read origin/typo" "and names it"
}

# The PR that switches tiering on: its base has no file, so nothing trusted names
# the workflow. A green ci.yml run must not stand in for it, and neither may the
# refusal depend on ci.yml being absent.
test_a_base_without_config_is_refused() {
    need_jq || return 0
    local SHA none head h NO_CI_YML
    command rm -rf "$SB/repo"
    command env "${GIT_SCRUB[@]/#/-u}" git init -q "$SB/repo"
    commit_config -
    none="$SHA"
    commit_config 'full_run_workflow: full.yml'
    head="$SHA"
    for NO_CI_YML in "" 1; do
        for h in "$head" "$none"; do
            run_in_repo "$h" --base "$none"
            assert_exit 3 "$RC" "the base has no config (ci.yml ${NO_CI_YML:+not }in the repo)"
            assert_contains "$OUT" "pass it with --workflow" "and says what to do"
            assert_not_contains "$OUT" "result=" "never a result"
            assert_equals "" "$(gh_log)" "before any gh call"
        done
    done
    NO_CI_YML=""
    run_in_repo "$head" --workflow full.yml
    assert_equals "0 full.yml" "$RC $(asked_for)" "the confirmed name, passed with --workflow"
}
