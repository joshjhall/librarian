# shellcheck shell=bash
# 60-merge-when-green.sh — merge-when-green.sh, the sha-pinned GitLab batch
# merger (#1434). Sourced by tests/validate-waiters.sh; uses
# tests/lib/waiters-sandbox.sh.
#
# The stub is keyed on the WHOLE argv, so mg_put is the only merge call it will
# answer: a merge without `sha=<expected>` has no fixture and turns the run into
# RC=99. The mutation fragment proves that by dropping the pin.
#
# Each MR document is read once before the first merge (call 1), once per poll
# (call 2 …), once more right before its merge call (3), and again after a merge
# call that did not settle it (4).

MG_SHA="0123456789abcdef0123456789abcdef01234567"
MG_SHA2="1123456789abcdef0123456789abcdef01234567"
MG_OTHER="fedcba9876543210fedcba9876543210fedcba98"
MG_LAND="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

mg_ep() { command printf 'glab api projects/grp%%2Fapp/merge_requests/%s' "$1"; }
mg_mrp() { command printf '%s/pipelines?per_page=100&page=1' "$(mg_ep "$1")"; }
mg_shap() { command printf 'glab api projects/grp%%2Fapp/pipelines?sha=%s&per_page=100&page=1' "$1"; }
mg_put() {
    command printf '%s/merge --method PUT --raw-field sha=%s --field should_remove_source_branch=false' \
        "$(mg_ep "$1")" "$2"
}

# mg_mr STATE SHA [DETAILED_STATUS] [LANDED] [HEAD_PIPELINE] [TARGET] — one MR document (real fields).
mg_mr() {
    local landed=null
    [ -z "${4:-}" ] || landed="\"$4\""
    command printf '{"state":"%s","sha":"%s","detailed_merge_status":"%s","merge_commit_sha":%s,"squash_commit_sha":null,"head_pipeline":%s,"target_branch":"%s"}' \
        "$1" "$2" "${3:-mergeable}" "$landed" "${5:-null}" "${6:-release/1}"
}
mg_pl() { command printf '{"id":%s,"sha":"%s","ref":"%s","status":"%s","source":"push"}' "$1" "$2" "${4:-feat}" "$3"; }

# mg_open IID SHA PIPELINE_STATUS [DETAILED_STATUS] — an open MR at SHA whose
# branch and MR pipelines are both PIPELINE_STATUS.
mg_open() {
    wfx "$(mg_ep "$1")" "$(mg_mr opened "$2" "${4:-mergeable}")"
    wfx "$(mg_mrp "$1")" "[$(mg_pl "${1}2" "$2" "$3" "refs/merge-requests/$1/head")]"
    wfx "$(mg_shap "$2")" "[$(mg_pl "${1}1" "$2" "$3")]"
}

# mg_target BRANCH [ENTRY…] — the tip of a target branch (url-encoded) and its root
# tree, which holds a README and each ENTRY (see mg_entry). Read before every merge (#1898).
MG_TIP="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
MG_TREE_EP="glab api projects/grp%2Fapp/repository/tree?ref=$MG_TIP&per_page=100&page=1"
mg_entry() { command printf '{"name":"%s","type":"blob","path":"%s","mode":"%s"}' "$1" "$1" "${2:-100644}"; }
mg_target() {
    local tree e
    wfx "glab api projects/grp%2Fapp/repository/branches/$1" "{\"name\":\"x\",\"commit\":{\"id\":\"$MG_TIP\"}}"
    shift
    tree="$(mg_entry README)"
    for e in "$@"; do tree="$tree,$e"; done
    wfx "$MG_TREE_EP" "[$tree]"
}

# mg_file LINE… — the batch file.
mg_file() { command printf '%s\n' "$@" >"$WF_FX/batch"; }

# run_mg ARGS… — merge-when-green.sh at the ceiling (one poll, then exit 9 if
# anything still waits), so a tool error misread as waiting comes back 9.
run_mg() {
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --elapsed-min 45 --interval 0 "$@"
}

mg_calls() { command cat "$WF_FX/calls"; }

# mg_ready — a fresh case: !7 open, green, and its pinned merge accepted.
mg_ready() {
    new_case
    mg_file "grp/app 7 $MG_SHA"
    # A default branch that needs url-encoding, on purpose.
    wfx "glab api projects/grp%2Fapp" '{"default_branch":"release/1"}'
    mg_target release%2F1
    mg_open 7 "$MG_SHA" success
    wfx "$(mg_put 7 "$MG_SHA")" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")"
}

# The guard on this suite's own fixtures (as test_stub_refuses_invented_gh_fields):
# a field GitLab never returns is refused, on each endpoint kind the pair reads.
test_stub_refuses_invented_glab_fields() {
    mg_ready
    wfx "$(mg_ep 7)" "{\"invented_mr\":1,\"state\":\"opened\"}"
    run_mg
    assert_exit 99 "$RC" "an invented MR field is refused"
    assert_contains "$ERR" "field(s) 'invented_mr'" "and named"
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "{\"invented_put\":1,\"state\":\"merged\"}"
    run_mg
    assert_exit 99 "$RC" "an invented field in the merge answer is refused"
    assert_contains "$ERR" "field(s) 'invented_put'" "and named"
    mb_case success success
    wfx "$(mb_jobs 11)" '[{"invented_job":1}]'
    run_mb
    assert_exit 99 "$RC" "an invented job field is refused"
    assert_contains "$ERR" "field(s) 'invented_job'" "and named"
}

# --- terminal states --------------------------------------------------------------

# Also replayed by the mutation fragment against a copy that drops the pin.
mg_pinned_merge() {
    mg_ready
    command printf 'grp/old %s\n' "$MG_OTHER" >"$WF_FX/merged" # an earlier run's
    run_mg --merged-out "$WF_FX/merged"
}

test_merge_batch_merged() {
    mg_pinned_merge
    assert_exit 0 "$RC" "green at the reviewed sha -> merged -> 0: $ERR"
    assert_contains "$OUT" "project=grp/app mr=7 sha=$MG_SHA state=merged merge_sha=$MG_LAND detail=merged-by-this-run" \
        "one line names the MR, the pin and the landed commit"
    assert_equals pass "$(val result)" "result=pass"
    assert_equals "summary=batch total=1 waiting=0 merged=1 skipped_red=0 skipped_blocked=0 human_merge=0 head_moved=0 closed=0" \
        "$(command printf '%s\n' "$OUT" | command tail -n 1)" "the summary is the last line"
    assert_contains "$(mg_calls)" "sha=$MG_SHA --field should_remove_source_branch=false" \
        "the merge is pinned and keeps the source branch"
    assert_equals "grp/old $MG_OTHER"$'\n'"grp/app $MG_LAND" "$(command cat "$WF_FX/merged")" \
        "--merged-out feeds wait-merged-batch.sh, and keeps an earlier run's lines"
}

test_merge_batch_skipped_red() {
    mg_ready
    wfx "$(mg_mrp 7)" "[$(mg_pl 72 "$MG_SHA" failed refs/merge-requests/7/head)]"
    run_mg
    assert_exit 1 "$RC" "one of the two pipelines is red -> 1"
    assert_contains "$OUT" "state=skipped-red detail=71:feat:success,72:refs/merge-requests/7/head:failed" "it names the red pipeline"
    assert_not_contains "$(mg_calls)" "--method PUT" "a red MR is never merged"
}

test_merge_batch_skipped_ci() {
    mg_ready
    mg_open 7 "$MG_SHA" skipped
    run_mg
    assert_exit 1 "$RC" "every pipeline skipped: no CI ran -> 1"
    assert_contains "$OUT" "state=skipped-blocked detail=pipelines-skipped:71:feat:skipped" "and says so"
    assert_not_contains "$(mg_calls)" "--method PUT" "never merged"
}

test_merge_batch_other_target() {
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "" prod)"
    run_mg
    assert_exit 1 "$RC" "the sha pin does not cover a retarget -> 1"
    assert_contains "$OUT" "state=skipped-blocked detail=target-branch:prod" "it names the target"
    assert_not_contains "$(mg_calls)" "--method PUT" "not merged"
    mg_target prod
    run_mg --any-target
    assert_exit 0 "$RC" "--any-target merges it: $ERR"
}

test_merge_batch_changes_before_the_merge() {
    local want doc
    for want in "skipped-blocked detail=target-branch:prod" "head-moved head=$MG_OTHER" \
        "skipped-blocked detail=conflict" "skipped-red detail=71:feat:success,72:refs/merge-requests/7/head:success,90:feat:failed"; do
        case "$want" in
            *prod) doc="$(mg_mr opened "$MG_SHA" mergeable "" "" prod)" ;;
            head*) doc="$(mg_mr opened "$MG_OTHER")" ;;
            skipped-red*) doc="$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 90 "$MG_LAND" failed)")" ;;
            *) doc="$(mg_mr opened "$MG_SHA" conflict)" ;;
        esac
        mg_ready
        wfx "$(mg_ep 7)" "$doc" .3
        run_mg
        assert_exit 1 "$RC" "changed while its pipelines were read -> 1: $want"
        assert_contains "$OUT" "state=$want" "the last read decides: $want"
        assert_not_contains "$(mg_calls)" "--method PUT" "not merged: $want"
    done
}

# A retry keeps the pipeline's id, so the lists read before it still say success.
test_merge_batch_head_pipeline_retried_before_the_merge() {
    local status
    for status in running failed; do
        mg_ready
        wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 71 "$MG_SHA" "$status")")" .3
        wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 71 "$MG_SHA" "$status")")" .4
        wfx "$(mg_mrp 7)" "[$(mg_pl 71 "$MG_SHA" failed)]" .2
        wfx "$(mg_shap "$MG_SHA")" "[$(mg_pl 71 "$MG_SHA" failed)]" .2
        run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
        assert_exit 1 "$RC" "listed green, $status at the last read, red on the next poll -> 1: $ERR"
        assert_contains "$OUT" "state=waiting detail=71:feat:$status" "the last read withholds the merge: $status"
        assert_contains "$OUT" "state=skipped-red" "the next poll's lists decide: $status"
        assert_not_contains "$(mg_calls)" "--method PUT" "not merged: $status"
    done
}

test_merge_batch_accepted_then_locked() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "$(mg_mr opened "$MG_SHA")"
    wfx "$(mg_ep 7)" "$(mg_mr locked "$MG_SHA")" .4
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA")" .5
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")" .6
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "accepted, locked, open again, merged -> 0: $ERR"
    assert_equals 1 "$(command grep -c -e '--method PUT' "$WF_FX/calls")" "the merge is asked for once"
}

test_merge_batch_same_commit_twice() {
    mg_ready
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA"
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open)"
    wfx "$(mg_ep 8)" "$(mg_mr merged "$MG_SHA" not_open)"
    run_mg --merged-out "$WF_FX/merged"
    assert_exit 0 "$RC" "two fast-forward MRs that landed one commit: $ERR"
    assert_equals "grp/app $MG_SHA" "$(command cat "$WF_FX/merged")" "listed once, or the verifier refuses the file"
    # A re-run spells the path in another case; the verifier would call it a duplicate.
    command printf 'Grp/App %s\n' "$MG_SHA" >"$WF_FX/merged"
    run_mg --merged-out "$WF_FX/merged"
    assert_exit 0 "$RC" "the same batch again: $ERR"
    assert_equals "Grp/App $MG_SHA" "$(command cat "$WF_FX/merged")" "a project path in another case is the same project"
}

# One that is not in the MR's list: only head_pipeline ties it to the MR.
test_merge_batch_head_pipeline_gates() {
    local hp="refs/merge-requests/7/merge"
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 79 "$MG_OTHER" failed "$hp")")"
    run_mg
    assert_exit 1 "$RC" "green branch pipelines, red merged-results pipeline -> 1"
    assert_contains "$OUT" "state=skipped-red" "it is skipped"
    assert_contains "$OUT" "79:$hp:failed" "and the red pipeline is named"
    assert_not_contains "$(mg_calls)" "--method PUT" "never merged"
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 79 "$MG_OTHER" running "$hp")")"
    run_mg
    assert_exit 9 "$RC" "a running merged-results pipeline -> waiting"
    assert_not_contains "$(mg_calls)" "--method PUT" "not merged while it runs"
}

# mg_mres STATUS [SOURCE_PARENT] — mg_ready, but the MR's only pipeline is a
# merged-results one, on a merge commit built from SOURCE_PARENT (default: MG_SHA).
MG_MERGE="cccccccccccccccccccccccccccccccccccccccc"
MG_COMMIT_EP="glab api projects/grp%2Fapp/repository/commits/$MG_MERGE"
mg_mres() {
    local p
    mg_ready
    p="$(mg_pl 79 "$MG_MERGE" "$1" refs/merge-requests/7/merge)"
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$p")"
    wfx "$(mg_mrp 7)" "[$p]"
    wfx "$(mg_shap "$MG_SHA")" "[]"
    wfx "$MG_COMMIT_EP" "{\"id\":\"$MG_MERGE\",\"parent_ids\":[\"$MG_LAND\",\"${2:-$MG_SHA}\"]}"
}

test_merge_batch_merged_results_only() {
    mg_mres success
    run_mg
    assert_exit 0 "$RC" "only a green merged-results pipeline of the reviewed sha -> merged: $ERR"
    assert_contains "$OUT" "state=merged merge_sha=$MG_LAND detail=merged-by-this-run" "by this run"
    assert_contains "$(mg_calls)" "--raw-field sha=$MG_SHA" "pinned to the MR head, not the merge commit"
    assert_equals 1 "$(command grep -cxF "$MG_COMMIT_EP" "$WF_FX/calls")" "judged twice, but the commit is read once"
    mg_mres failed
    run_mg
    assert_exit 1 "$RC" "only a red one -> 1, not a wait to the ceiling"
    assert_contains "$OUT" "state=skipped-red detail=79:refs/merge-requests/7/merge:failed" "it is named"
    assert_not_contains "$(mg_calls)" "--method PUT" "a red one never merges"
    mg_mres running
    run_mg
    assert_exit 9 "$RC" "a running one -> waiting"
    assert_not_contains "$(mg_calls)" "--method PUT" "not merged while it runs"
    mg_mres success "$MG_OTHER"
    run_mg
    assert_exit 9 "$RC" "a green one built from an earlier head -> waiting"
    assert_contains "$OUT" "detail=no-pipelines-yet" "it does not count"
    assert_not_contains "$(mg_calls)" "--method PUT" "and never merges the reviewed sha"
}

# The highest id was built from an earlier head; the red one of this head is behind it.
test_merge_batch_merged_results_out_of_order() {
    mg_mres failed
    wfx "$(mg_mrp 7)" "[$(mg_pl 80 "$MG_SHA2" success refs/merge-requests/7/merge),$(mg_pl 79 "$MG_MERGE" failed refs/merge-requests/7/merge)]"
    wfx "$(mg_shap "$MG_SHA")" "[$(mg_pl 71 "$MG_SHA" success)]"
    wfx "glab api projects/grp%2Fapp/repository/commits/$MG_SHA2" "{\"id\":\"$MG_SHA2\",\"parent_ids\":[\"$MG_LAND\",\"$MG_OTHER\"]}"
    # The MR names the newer one, so only the walk can find the red one.
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 80 "$MG_SHA2" success refs/merge-requests/7/merge)")"
    run_mg
    assert_exit 1 "$RC" "a red one behind a newer one for an earlier head -> 1: $ERR"
    assert_contains "$OUT" "79:refs/merge-requests/7/merge:failed" "and it is the one named"
    assert_not_contains "$(mg_calls)" "--method PUT" "not merged"
}

# Two merge commits of the reviewed sha: the newer run was skipped, the older failed.
test_merge_batch_skipped_merged_results_hides_nothing() {
    mg_mres failed
    wfx "$(mg_mrp 7)" "[$(mg_pl 80 "$MG_SHA2" skipped refs/merge-requests/7/merge),$(mg_pl 79 "$MG_MERGE" failed refs/merge-requests/7/merge)]"
    wfx "$(mg_shap "$MG_SHA")" "[$(mg_pl 71 "$MG_SHA" success)]"
    wfx "glab api projects/grp%2Fapp/repository/commits/$MG_SHA2" "{\"id\":\"$MG_SHA2\",\"parent_ids\":[\"$MG_LAND\",\"$MG_SHA\"]}"
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" mergeable "" "$(mg_pl 80 "$MG_SHA2" skipped refs/merge-requests/7/merge)")"
    run_mg
    assert_exit 1 "$RC" "a failure behind a skipped run of the same head -> 1: $ERR"
    assert_contains "$OUT" "state=skipped-red" "it still counts"
    assert_not_contains "$(mg_calls)" "--method PUT" "not merged"
}

test_merge_batch_later_pages() {
    local ep
    mg_ready
    ep="$(mg_ep 7)/pipelines?per_page=1&page="
    wfx "${ep}1" "[]"
    ep="glab api projects/grp%2Fapp/pipelines?sha=$MG_SHA&per_page=1&page="
    wfx "${ep}1" "[$(mg_pl 71 "$MG_SHA" success)]"
    wfx "${ep}2" "[$(mg_pl 72 "$MG_SHA" failed other)]"
    wfx "${ep}3" "[]"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=1 run_mg
    assert_exit 1 "$RC" "a red pipeline on page 2 -> 1: $ERR"
    assert_contains "$OUT" "state=skipped-red detail=71:feat:success,72:other:failed" "both pages count"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=1 LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=1 run_mg
    assert_exit 3 "$RC" "a list still full at the page cap -> 3, never green"
    assert_not_contains "$(mg_calls)" "--method PUT" "neither run merged"
}

test_merge_batch_merged_at_another_head() {
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_OTHER" not_open "$MG_LAND")"
    run_mg --merged-out "$WF_FX/merged"
    assert_exit 1 "$RC" "merged at an unreviewed head -> 1"
    assert_equals "project=grp/app mr=7 sha=$MG_SHA state=head-moved head=$MG_OTHER merge_sha=$MG_LAND detail=merged-at-another-head" \
        "$(command printf '%s\n' "$OUT" | command head -n 1)" "it says what landed"
    assert_output_empty "$(command cat "$WF_FX/merged")" "it is not listed as a merge of the reviewed sha"
    assert_not_contains "$(mg_calls)" "--method PUT" "and no merge was asked for"

    # Asked for, then landed at another head: an automatic rebase, or a push.
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "$(mg_mr opened "$MG_SHA")"
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_OTHER" not_open "$MG_LAND")" .5
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0 --merged-out "$WF_FX/merged"
    assert_exit 1 "$RC" "accepted, then merged at another head -> 1: $ERR"
    assert_contains "$OUT" "merge_sha=$MG_LAND detail=merged-at-another-head-after-this-run-asked" "it says this run asked"
    assert_output_empty "$(command cat "$WF_FX/merged")" "and is not vouched for either"
}

test_merge_batch_head_moved() {
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_OTHER")"
    run_mg
    assert_exit 1 "$RC" "head moved since review -> 1"
    assert_equals "project=grp/app mr=7 sha=$MG_SHA state=head-moved head=$MG_OTHER" \
        "$(command printf '%s\n' "$OUT" | command head -n 1)" "it names the new head, and no merge_sha: nothing merged"
    assert_not_contains "$(mg_calls)" "--method PUT" "a moved head is never merged"
}

test_merge_batch_head_moves_at_the_merge() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" '{"message":"SHA does not match HEAD of source branch"}'
    wfx "$(mg_put 7 "$MG_SHA")" 1 .rc
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_OTHER")" .4
    run_mg
    assert_exit 1 "$RC" "GitLab refuses the stale pin -> head-moved, not a tool error: $ERR"
    assert_contains "$OUT" "state=head-moved head=$MG_OTHER" "the re-read names the new head"
}

test_merge_batch_closed() {
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr closed "$MG_SHA")"
    run_mg
    assert_exit 1 "$RC" "closed -> 1"
    assert_contains "$OUT" "mr=7 sha=$MG_SHA state=closed" "state=closed"
}

test_merge_batch_blocked() {
    mg_ready
    mg_open 7 "$MG_SHA" success conflict
    run_mg
    assert_exit 1 "$RC" "green but in conflict -> 1, not a wait to the ceiling"
    assert_contains "$OUT" "state=skipped-blocked detail=conflict" "it names the reason"
    assert_not_contains "$(mg_calls)" "--method PUT" "a blocked MR is never merged"
}

test_merge_batch_already_merged() {
    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")"
    run_mg --merged-out "$WF_FX/merged"
    assert_exit 0 "$RC" "a re-run over a merged MR -> 0"
    assert_contains "$OUT" "state=merged merge_sha=$MG_LAND detail=already-merged" "recognized, not repeated"
    assert_not_contains "$(mg_calls)" "--method PUT" "never merged twice"
    assert_equals "grp/app $MG_LAND" "$(command cat "$WF_FX/merged")" "and still listed for the verifier"
}

test_merge_batch_mixed() {
    mg_ready
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA2"
    mg_open 8 "$MG_SHA2" failed
    run_mg
    assert_exit 1 "$RC" "one merged, one red -> 1: $ERR"
    assert_contains "$OUT" "total=2 waiting=0 merged=1 skipped_red=1" "the red MR does not stop the green one"
}

# --- waiting ----------------------------------------------------------------------

test_merge_batch_waiting() {
    mg_ready
    mg_open 7 "$MG_SHA" running
    run_mg
    assert_exit 9 "$RC" "running at the ceiling -> 9"
    assert_contains "$OUT" "state=waiting detail=71:feat:running" "the wait says what it waits for"
    assert_contains "$OUT" "summary=batch total=1 waiting=1" "and the summary counts it"

    mg_ready
    wfx "$(mg_mrp 7)" "[]"
    wfx "$(mg_shap "$MG_SHA")" "[]"
    run_mg
    assert_exit 9 "$RC" "no pipeline yet is waiting, never green"
    assert_contains "$OUT" "detail=no-pipelines-yet" "and says so"

    mg_ready
    mg_open 7 "$MG_SHA" success checking
    run_mg
    assert_exit 9 "$RC" "a mergeability check still running -> waiting"
    assert_not_contains "$(mg_calls)" "--method PUT" "nothing was merged while waiting"

    mg_ready
    wfx "$(mg_ep 7)" "$(mg_mr locked "$MG_SHA")"
    run_mg
    assert_exit 9 "$RC" "a merge in progress -> waiting"

    mg_ready
    mg_open 7 "$MG_SHA" running
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 1 --elapsed-min 15 --interval 0
    assert_exit 8 "$RC" "L1 at the checkpoint -> 8"
}

test_merge_batch_turns_green() {
    mg_ready
    wfx "$(mg_shap "$MG_SHA")" "[$(mg_pl 71 "$MG_SHA" running)]" .1
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "running, then green -> merged: $ERR"
    assert_equals 2 "$(command printf '%s\n' "$OUT" | command grep -c '^project=')" "one line per state change"
}

test_merge_batch_accepted_but_not_landed() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "$(mg_mr opened "$MG_SHA")"
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")" .6
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "accepted, lands later -> 0: $ERR"
    assert_contains "$OUT" "detail=merge-accepted-not-landed" "the gap is reported"
    assert_equals 1 "$(command grep -c -e '--method PUT' "$WF_FX/calls")" "and the merge is asked for once"
}

test_merge_batch_accepted_then_dropped() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "$(mg_mr opened "$MG_SHA")"
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" conflict)" .5
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 1 "$RC" "accepted, then dropped with a conflict -> 1, not a wait: $ERR"
    assert_contains "$OUT" "state=skipped-blocked detail=merge-accepted-then:conflict" "it names the reason"
    assert_equals 1 "$(command grep -c -e '--method PUT' "$WF_FX/calls")" "and is not asked for again"
}

test_merge_batch_failed_call_lands_later() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "" .hang
    wfx "$(mg_ep 7)" "$(mg_mr locked "$MG_SHA")" .4
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")" .5
    LIBRARIAN_MERGE_TIMEOUT=1 run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "timed out, still merging, then merged -> 0: $ERR"
    assert_contains "$OUT" "merge_sha=$MG_LAND detail=merged-after-this-run-asked" "a later poll still knows this run asked"
    # The same, but the merge lands between a poll's first read and its last one.
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "" .hang
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" checking)" .4
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA")" .5
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")" .6
    LIBRARIAN_MERGE_TIMEOUT=1 run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "landed before the read that confirms a merge -> 0: $ERR"
    assert_contains "$OUT" "merge_sha=$MG_LAND detail=merged-after-this-run-asked" "that read knows it too"
}

# --- a merge call that fails --------------------------------------------------------

test_merge_batch_failed_call_that_landed() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" "" .hang
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")" .4
    LIBRARIAN_MERGE_TIMEOUT=1 run_mg
    assert_exit 0 "$RC" "a timed-out merge that landed is merged: $ERR"
    assert_contains "$OUT" "state=merged merge_sha=$MG_LAND" "and reported"
}

test_merge_batch_failed_call_then_blocked() {
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" 1 .rc
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA" need_rebase)" .4
    run_mg
    assert_exit 1 "$RC" "refused because the target moved -> skipped, not a tool error: $ERR"
    assert_contains "$OUT" "state=skipped-blocked detail=need_rebase" "it names the reason"
}

test_merge_batch_tool_error_keeps_the_report() {
    mg_ready
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA2"
    mg_open 8 "$MG_SHA2" success
    wfx "$(mg_put 8 "$MG_SHA2")" 1 .rc
    wfx "$(mg_put 8 "$MG_SHA2")" 'glab: 401 Unauthorized' .err
    run_mg
    assert_exit 3 "$RC" "a refused merge on a mergeable MR -> 3"
    assert_contains "$ERR" "401 Unauthorized" "with glab's own words"
    assert_contains "$OUT" "mr=7 sha=$MG_SHA state=merged" "the MR merged before it was still reported"
    assert_contains "$OUT" "summary=batch total=2 waiting=1 merged=1" "and the summary still prints"
}

test_merge_batch_reads_all_before_merging() {
    mg_ready
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA2"
    wfx "$(mg_ep 8)" 1 .rc
    wfx "$(mg_ep 8)" 'glab: 404 Not Found' .err
    run_mg
    assert_exit 3 "$RC" "an unreadable MR -> 3"
    assert_not_contains "$(mg_calls)" "--method PUT" "and nothing was merged first"
}

# --- tool errors (replayed by 90-mutation.sh) ----------------------------------------

merge_batch_tool_error_cases() {
    local want="$1"
    mg_ready
    wfx "$(mg_ep 7)" 1 .rc
    wfx "$(mg_ep 7)" 'glab: 401 Unauthorized' .err
    run_mg
    assert_exit "$want" "$RC" "merge batch: an auth error"
    mg_ready
    wfx "$(mg_ep 7)" "" .hang
    PROBE=1 run_mg
    assert_exit "$want" "$RC" "merge batch: a hanging glab"
    mg_ready
    wfx "$(mg_shap "$MG_SHA")" '<html>502</html>'
    run_mg
    assert_exit "$want" "$RC" "merge batch: an unparseable pipeline list"
    mg_mres success
    wfx "$MG_COMMIT_EP" 1 .rc
    run_mg
    assert_exit "$want" "$RC" "merge batch: an unreadable merged-results commit"
    mg_ready
    wfx "glab api projects/grp%2Fapp" '{"default_branch":null}'
    run_mg
    assert_exit "$want" "$RC" "merge batch: a project with no default branch"
    assert_not_contains "$(mg_calls)" "--method PUT" "merge batch: and nothing merged"
}

merge_batch_garbage_cases() {
    mg_ready
    wfx "$(mg_ep 7)" '<html>502</html>'
    run_mg
    assert_exit 3 "$RC" "an unparseable MR -> 3"
    mg_ready
    wfx "$(mg_ep 7)" "{\"state\":\"opened\",\"sha\":\"$MG_SHA\"}"
    run_mg
    assert_exit 3 "$RC" "an MR without detailed_merge_status -> 3"
    mg_ready
    wfx "$(mg_put 7 "$MG_SHA")" '<html>200</html>'
    run_mg
    assert_exit 3 "$RC" "an unreadable merge answer on a still-open MR -> 3"
}

test_merge_batch_tool_errors() {
    merge_batch_tool_error_cases 3
    merge_batch_garbage_cases
}

# --- arguments and the batch file ----------------------------------------------------

test_merge_batch_refuses_bad_files() {
    local bad
    for bad in "" "grp/app 7" "grp/app 7 $MG_SHA extra" "app 7 $MG_SHA" "grp/app !7 $MG_SHA" \
        "grp/app 7 ${MG_SHA:0:12}" "# comment" "grp/app 7 $MG_SHA"$'\r'; do
        mg_ready
        mg_file "grp/app 7 $MG_SHA" "$bad"
        run_mg
        assert_exit 2 "$RC" "a bad line is refused: '$bad'"
        assert_contains "$ERR" "line 2:" "and named: '$bad'"
        assert_output_empty "$(mg_calls)" "before anything is contacted: '$bad'"
    done
    mg_ready
    mg_file "grp/app 7 $MG_SHA" "Grp/App 7 $MG_SHA2"
    run_mg
    assert_exit 2 "$RC" "the same MR twice is refused"
    mg_ready
    : >"$WF_FX/batch"
    run_mg
    assert_exit 2 "$RC" "an empty file is refused, never an empty success"
}

# The merge has landed by then, so losing its line must be loud: the verifier
# would never look at it.
test_merge_batch_merged_out_fails_after_the_merge() {
    mg_ready
    command mkdir "$WF_FX/hook"
    command cat >"$WF_FX/hook/glab" <<'HOOK'
#!/usr/bin/env bash
case "$*" in *"--method PUT"*) rm -f "$WF_FX/merged" && mkdir "$WF_FX/merged" ;; esac
exec "$WF_REAL_STUB" "$@"
HOOK
    command chmod +x "$WF_FX/hook/glab"
    WF_REAL_STUB="$WF_STUB_BIN/glab" WF_PATH="$WF_FX/hook:$WF_STUB_BIN:$PATH" run_mg --merged-out "$WF_FX/merged"
    assert_exit 3 "$RC" "a merge that could not be recorded -> 3"
    assert_contains "$OUT" "state=merged merge_sha=$MG_LAND" "the merge is still reported"
    assert_contains "$ERR" "could not write --merged-out" "and the lost line is named"
}

test_merge_batch_usage() {
    mg_ready
    run_waiter merge-when-green.sh --level 3
    assert_exit 2 "$RC" "--file is required"
    run_waiter merge-when-green.sh --file "$WF_FX/batch"
    assert_exit 2 "$RC" "--level is required"
    run_waiter merge-when-green.sh --file "$WF_FX/nope" --level 3
    assert_exit 2 "$RC" "a missing file"
    run_mg --merged-out ""
    assert_exit 2 "$RC" "an empty value is a failed substitution"
    run_mg --merged-out "$WF_FX/no/dir"
    assert_exit 2 "$RC" "an unwritable --merged-out"
    run_mg --merged-out "$WF_FX/batch"
    assert_exit 2 "$RC" "--merged-out over the batch file"
    assert_contains "$(command cat "$WF_FX/batch")" "$MG_SHA" "which is left intact"
    run_mg --force
    assert_exit 2 "$RC" "an unknown flag"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=200 run_mg
    assert_exit 2 "$RC" "a page size GitLab would silently cap"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=abc run_mg
    assert_exit 2 "$RC" "a page size that is not a number"
    LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=0 run_mg
    assert_exit 2 "$RC" "a page cap of zero"
    LIBRARIAN_MERGE_TIMEOUT=abc run_mg
    assert_exit 2 "$RC" "a merge timeout that is not a number"
    assert_output_empty "$(mg_calls)" "no usage error reaches GitLab"
    WF_PATH="$(wf_path_without glab)" run_mg
    assert_exit 3 "$RC" "glab not installed -> 3"
    assert_contains "$ERR" "glab not found" "and named"
}

# Killing the tool kills its shell, but not the command substitution the poll
# runs in. That orphan must not go on merging.
test_merge_batch_stops_merging_when_killed() {
    mg_ready
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA2"
    mg_open 8 "$MG_SHA2" success
    wfx "$(mg_put 7 "$MG_SHA")" "" .hang
    # The timed-out merge did land, so the orphan has a next MR to go on to.
    wfx "$(mg_ep 7)" "$(mg_mr merged "$MG_SHA" not_open "$MG_LAND")" .4
    local pid n=0 batch="$WF_FX/batch"
    PATH="$WF_STUB_BIN:$PATH" WF_FX="$WF_FX" LIBRARIAN_MERGE_TIMEOUT=2 \
        bash "$WAITERS/merge-when-green.sh" --file "$batch" --level 3 --interval 0 \
        >"$WF_FX/out" 2>"$WF_FX/stderr" &
    pid=$!
    while ! command grep -q -e '--method PUT' "$WF_FX/calls" && [ "$n" -lt 200 ]; do
        command sleep 0.1
        n=$((n + 1))
    done
    command kill -KILL "$pid"
    wait "$pid" 2>/dev/null || true
    # The orphaned poll gives up on !7 after its 2 s bound, finds that it landed,
    # and goes on to !8, where it must refuse.
    n=0
    while ! command grep -q 'the parent process is gone; not merging' "$WF_FX/stderr" && [ "$n" -lt 300 ]; do
        command sleep 0.1
        n=$((n + 1))
    done
    assert_contains "$(command cat "$WF_FX/stderr")" "the parent process is gone; not merging" "the orphan reached !8 and refused"
    assert_equals 1 "$(command grep -c -e '--method PUT' "$WF_FX/calls")" "only the merge already in flight was sent"
}
