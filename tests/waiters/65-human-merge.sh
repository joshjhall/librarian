# shellcheck shell=bash
# 65-human-merge.sh — merge-when-green.sh and the paths a target branch reserves for a
# human, review.human_merge_paths (#1898). Sourced by tests/validate-waiters.sh after
# 60-merge-when-green.sh, whose mg_* fixtures it builds on.
#
# A held case also asserts that no merge was asked for. mg_ready's merge call has a
# fixture, so a check that lets one through shows as a merge, not as a stub error.

MH_TRIAL="dddddddddddddddddddddddddddddddddddddddd"
MH_RAW="glab api projects/grp%2Fapp/repository/files/librarian.toml/raw?ref=$MG_TIP"
MH_COMMIT="glab api projects/grp%2Fapp/repository/commits/$MH_TRIAL"
MH_COMPARE="glab api projects/grp%2Fapp/repository/compare?from=$MG_TIP&to=$MH_TRIAL&straight=true"

mh_toml() { command printf 'schema_version = 1\n[review]\nhuman_merge_paths = [%s]\n' "$1"; }
# mh_d OLD [NEW] [A_MODE] [B_MODE] — one entry of a diff.
mh_d() {
    command printf '{"old_path":"%s","new_path":"%s","a_mode":"%s","b_mode":"%s"}' \
        "$1" "${2:-$1}" "${3:-100644}" "${4:-100644}"
}
mh_versions() { command printf '%s/versions?per_page=100&page=1' "$(mg_ep "$1")"; }
# mh_version IID SHA DIFFS REAL_SIZE [STATE] — the MR's own diff.
mh_version() {
    wfx "$(mh_versions "$1")" "[{\"id\":4,\"head_commit_sha\":\"$MG_OTHER\"},{\"id\":5,\"head_commit_sha\":\"$2\"}]"
    wfx "$(mg_ep "$1")/versions/5" \
        "{\"id\":5,\"head_commit_sha\":\"$2\",\"state\":\"${5:-collected}\",\"real_size\":\"$4\",\"diffs\":[$3]}"
}
# mh_merge DIFFS [TIMED_OUT] — what the trial merge changes.
mh_merge() { wfx "$MH_COMPARE" "{\"compare_timeout\":${2:-false},\"diffs\":[$1]}"; }

# mh_case TOML DIFF… — !7 is ready to merge and changes DIFF…; its target holds TOML.
mh_case() {
    local toml="$1" diffs="" d n
    shift
    n=$#
    for d in "$@"; do diffs="$diffs${diffs:+,}$d"; done
    mg_ready
    mg_target release%2F1 "$(mg_entry librarian.toml)"
    wfx "$MH_RAW" "$toml"
    mh_version 7 "$MG_SHA" "$diffs" "$n"
    wfx "$(mg_ep 7)/merge_ref" "{\"commit_id\":\"$MH_TRIAL\"}"
    wfx "$MH_COMMIT" "{\"id\":\"$MH_TRIAL\",\"parent_ids\":[\"$MG_TIP\",\"$MG_SHA\"]}"
    mh_merge "$diffs"
}

# mh_held LABEL PAIRS — the run ended with !7 in the state PAIRS, unmerged.
mh_held() {
    assert_exit 1 "$RC" "$1: $ERR"
    assert_contains "$OUT" "project=grp/app mr=7 sha=$MG_SHA state=$2"$'\n' "$1: reported"
    assert_not_contains "$(mg_calls)" "--method PUT" "$1: not merged"
}

# Also replayed by the mutation fragment against a copy without the check.
mh_reserved() {
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)" "$(mh_d ci/deploy.yml)"
    run_mg
}

test_human_merge_reserved() {
    mh_reserved
    mh_held "a reserved path" "human-merge matched=1 paths=ci/deploy.yml"
    assert_contains "$OUT" "skipped_blocked=0 human_merge=1" "and counted"
    run_mg --any-target
    mh_held "--any-target does not override it" "human-merge matched=1 paths=ci/deploy.yml"
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
    run_mg
    assert_exit 0 "$RC" "no reserved path -> merged: $ERR"
}

test_human_merge_config_itself() {
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d librarian.toml)"
    run_mg
    mh_held "the list itself" "human-merge matched=1 paths=librarian.toml"
}

# The MR drops the list; only the target's copy has a fixture, so a read at the MR's sha
# would be RC=99.
test_human_merge_reads_the_target() {
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d librarian.toml)" "$(mh_d ci/deploy.yml)"
    run_mg
    mh_held "an MR that removes the list" "human-merge matched=2 paths=ci/deploy.yml,librarian.toml"
    assert_equals "$MH_RAW" "$(command grep librarian.toml "$WF_FX/calls")" "the file is read once, at the target's tip"
    # And an MR that adds one is not held to it.
    mh_case "" "$(mh_d librarian.toml)" "$(mh_d ci/deploy.yml)"
    mg_target release%2F1
    run_mg
    assert_exit 0 "$RC" "an MR that adds the list: $ERR"
}

test_human_merge_no_policy() {
    local toml
    for toml in "" $'schema_version = 1\n' "$(mh_toml '')"; do
        mh_case "$toml" "$(mh_d librarian.toml)"
        [ -n "$toml" ] || mg_target release%2F1
        run_mg
        assert_exit 0 "$RC" "no list -> merged as before: '$toml' $ERR"
        assert_contains "$OUT" "detail=merged-by-this-run" "by this run: '$toml'"
        assert_not_contains "$(mg_calls)" "/versions" "and its diff is never read: '$toml'"
    done
}

test_human_merge_unusable_config() {
    local toml
    for toml in "garbage" "" "$(mh_toml '"/ok", "!ci"')"; do
        mh_case "$toml" "$(mh_d src/a.sh)"
        run_mg
        mh_held "unusable: '$toml'" "skipped-blocked detail=human-merge-unknown:librarian.toml-unusable"
        assert_contains "$ERR" "that is about grp/app!7" "stderr names the MR: '$toml'"
    done
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
    mg_target release%2F1 "$(mg_entry librarian.toml 120000)"
    run_mg
    mh_held "a symlink" "skipped-blocked detail=human-merge-unknown:librarian.toml-not-a-file"
    mg_target release%2F1 "$(mg_entry .librarian.toml)"
    run_mg
    mh_held "a misspelt name" "skipped-blocked detail=human-merge-unknown:librarian.toml-hidden"
}

test_human_merge_incomplete_lists() {
    local d
    d="$(mh_d src/a.sh)"
    mh_case "$(mh_toml '"/ci/"')" "$d"
    mh_version 7 "$MG_SHA" "$d" "1+"
    run_mg
    mh_held "GitLab says there are more" "skipped-blocked detail=human-merge-unknown:diff-incomplete"
    mh_version 7 "$MG_SHA" "$d" 2
    run_mg
    mh_held "fewer files than it counted" "skipped-blocked detail=human-merge-unknown:diff-incomplete"
    mh_version 7 "$MG_SHA" "$d" 1 overflow_diff_files_limit
    run_mg
    mh_held "an overflow state" "skipped-blocked detail=human-merge-unknown:diff-incomplete"
    mh_version 7 "$MG_SHA" "$d" 1
    mh_merge "$d" true
    run_mg
    mh_held "a comparison cut short" "skipped-blocked detail=human-merge-unknown:compare-incomplete"
}

test_human_merge_every_kind_of_change() {
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d ci/a.yml other/a.yml)"
    run_mg
    mh_held "a rename away" "human-merge matched=1 paths=ci/a.yml"
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d other/a.yml ci/a.yml)"
    run_mg
    mh_held "a rename into it" "human-merge matched=1 paths=ci/a.yml"
    mh_case "$(mh_toml '"/vendor/"')" "$(mh_d vendor vendor 160000 160000)"
    run_mg
    mh_held "a submodule, as a directory" "human-merge matched=1 paths=vendor/"
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d old/a.yml)"
    mh_merge "$(mh_d ci/a.yml)"
    run_mg
    mh_held "the target moved the file there" "human-merge matched=1 paths=ci/a.yml"
}

test_human_merge_shown_paths() {
    local n=10 diffs=()
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d 'ci/a b,c.yml')"
    run_mg
    mh_held "a space and a comma" 'human-merge matched=1 paths=ci/a\040b\054c.yml'
    # A non-ASCII byte makes printf %q write $'…', where both stay literal.
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d 'ci/é b,c.yml')"
    run_mg
    mh_held "a space and a comma beside a non-ASCII letter" \
        "human-merge matched=1 paths=\$'ci/\\303\\251\\040b\\054c.yml'"
    while [ "$n" -lt 35 ]; do
        diffs+=("$(mh_d "ci/$n")")
        n=$((n + 1))
    done
    mh_case "$(mh_toml '"/ci/"')" "${diffs[@]}"
    run_mg
    assert_contains "$OUT" "state=human-merge matched=25 paths=ci/10,ci/11," "all are counted"
    assert_contains "$OUT" ",ci/29"$'\n' "and 20 named"
}

test_human_merge_waits() {
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
    wfx "$(mh_versions 7)" "[{\"id\":5,\"head_commit_sha\":\"$MG_SHA\"},{\"id\":6,\"head_commit_sha\":\"$MG_OTHER\"}]"
    run_mg
    assert_exit 9 "$RC" "the newest diff is not the pinned sha's -> waiting: $ERR"
    assert_contains "$OUT" "state=waiting detail=human-merge-check:no-diff-for-this-sha-yet" "and says so"
    wfx "$(mh_versions 7)" "[]"
    run_mg
    assert_exit 9 "$RC" "no diff yet -> waiting: $ERR"
    assert_not_contains "$(mg_calls)" "--method PUT" "not merged meanwhile"

    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
    wfx "$MH_COMMIT" "{\"id\":\"$MH_TRIAL\",\"parent_ids\":[\"$MG_LAND\",\"$MG_SHA\"]}" .1
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "a trial merge into an older tip waits, the next one merges: $ERR"
    assert_contains "$OUT" "state=waiting detail=human-merge-check:target-moved" "the wait says why"
}

# The MR is retargeted after its paths were checked: the new branch reserves ci/.
test_human_merge_retarget() {
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d ci/a.yml)"
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "" prod)"
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA")" .2
    wfx "$MH_RAW" $'schema_version = 1\n' .1
    wfx "glab api projects/grp%2Fapp/repository/branches/prod" "{\"commit\":{\"id\":\"$MG_TIP\"}}"
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0 --any-target
    assert_contains "$OUT" "state=waiting detail=target-branch-changed" "the last read sees another target"
    mh_held "the new target is checked" "human-merge matched=1 paths=ci/a.yml"
}

test_human_merge_batch_goes_on() {
    local d
    d="$(mh_d src/a.sh)"
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d ci/a.yml)"
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA2"
    mg_open 8 "$MG_SHA2" success
    wfx "$(mg_put 8 "$MG_SHA2")" "$(mg_mr merged "$MG_SHA2" not_open "$MG_LAND")"
    mh_version 8 "$MG_SHA2" "$d" 1
    wfx "$(mg_ep 8)/merge_ref" "{\"commit_id\":\"$MG_MERGE\"}"
    wfx "$MG_COMMIT_EP" "{\"id\":\"$MG_MERGE\",\"parent_ids\":[\"$MG_TIP\",\"$MG_SHA2\"]}"
    wfx "${MH_COMPARE/$MH_TRIAL/$MG_MERGE}" "{\"compare_timeout\":false,\"diffs\":[$d]}"
    run_mg
    assert_exit 1 "$RC" "one held, one merged -> 1: $ERR"
    assert_contains "$OUT" "mr=7 sha=$MG_SHA state=human-merge" "the reserved one is held"
    assert_contains "$OUT" "mr=8 sha=$MG_SHA2 state=merged" "the free one merges"

    # GitLab answers 400 for one MR's trial merge: that says nothing about the next MR.
    wfx "$(mg_ep 7)/merge_ref" 1 .rc
    wfx "$(mg_ep 7)/merge_ref" "glab: 400 Bad request - Merge request is not mergeable (HTTP 400)" .err
    run_mg
    assert_exit 9 "$RC" "no trial merge for one -> it waits: $ERR"
    assert_contains "$OUT" "mr=7 sha=$MG_SHA state=waiting detail=human-merge-check:no-trial-merge" "and says so"
    assert_contains "$OUT" "mr=8 sha=$MG_SHA2 state=merged" "the other still merges"
    assert_not_contains "$(mg_calls)" "merge_requests/7/merge --method PUT" "the waiting one does not"
    # A rate limit is about the caller, so it stops the run.
    wfx "$(mg_ep 7)/merge_ref" "glab: 429 Too many requests (HTTP 429)" .err
    run_mg
    assert_exit 3 "$RC" "any other status is still a failed read"
}

# Replayed by 90-mutation.sh: a failed read is never "no list".
human_merge_tool_error_cases() {
    local want="$1" ep
    for ep in "glab api projects/grp%2Fapp/repository/branches/release%2F1" "$MG_TREE_EP" "$MH_RAW" \
        "$(mh_versions 7)" "$(mg_ep 7)/versions/5" "$(mg_ep 7)/merge_ref" "$MH_COMMIT" "$MH_COMPARE"; do
        mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
        wfx "$ep" 1 .rc
        run_mg
        assert_exit "$want" "$RC" "human merge: a failed read of ${ep#glab api projects/grp%2Fapp/}"
        assert_not_contains "$(mg_calls)" "--method PUT" "human merge: and nothing merged"
    done
}

test_human_merge_tool_errors() {
    human_merge_tool_error_cases 3
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
    wfx "$MH_COMPARE" '{"diffs":[]}'
    run_mg
    assert_exit 3 "$RC" "a comparison that does not say whether it is complete -> 3"
}

# merge-policy.sh fails after the API reads went well: never "not reserved".
test_human_merge_matcher_fails() {
    local m="$WF_SB/mutant-matcher" cmd rc
    mutant_copy "$m"
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    mh_case "$(mh_toml '"/ci/"')" "$(mh_d src/a.sh)"
    for cmd in match:4 match:2 match:0 patterns:2; do
        rc="${cmd#*:}"
        command printf '#!/usr/bin/env bash\n[ "$1" != %s ] || exit %s\nexec "%s" "$@"\n' \
            "${cmd%:*}" "$rc" "$WF_SCRIPTS/merge-policy.sh" >"$m/merge-policy.sh"
        run_mg
        if [ "$rc" = 4 ]; then
            mh_held "it cannot tell" "skipped-blocked detail=human-merge-unknown:cannot-match"
        else
            assert_exit 3 "$RC" "$cmd: not an answer -> 3: $ERR"
            assert_not_contains "$(mg_calls)" "--method PUT" "$cmd: not merged"
        fi
    done
}
