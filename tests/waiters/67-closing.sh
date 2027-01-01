# shellcheck shell=bash
# 67-closing.sh — merge-when-green.sh and a target branch that forbids a merge which
# would close an issue, merge.closing_keywords (#1931). Sourced by
# tests/validate-waiters.sh after 65-human-merge.sh: it builds on the mg_* fixtures of 60
# and the mh_* fixtures of 65.
#
# A held case also asserts that no merge was asked for, as in 65. Which words count is
# pinned in tests/validate-closing-keywords.sh.

CL_FORBID=$'[merge]\nclosing_keywords = "forbid"\n'
CL_COMMITS="glab api projects/grp%2Fapp/repository/commits?ref_name=$MG_TIP..$MG_SHA&per_page=100&page=1"
cl_issues() { command printf '%s/closes_issues?per_page=100&page=1' "$(mg_ep "$1")"; }

# cl_mr TITLE DESCRIPTION [SHA] — an open MR's document with its texts, both JSON
# strings without their quotes.
cl_mr() {
    local doc
    doc="$(mg_mr opened "${3:-$MG_SHA}")"
    command printf '%s,"title":"%s","description":"%s"}' "${doc%\}}" "$1" "$2"
}
cl_commit() { command printf '{"id":"%s","message":"%s"}' "$1" "$2"; } # SHA MESSAGE

# cl_texts — !7 has two commits, a title and a description, none with a keyword.
cl_texts() {
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Refs #12')"
    wfx "$CL_COMMITS" "[$(cl_commit "$MG_SHA" 'feat: x\n\nRefs #12'),$(cl_commit "$MG_OTHER" 'wip')]"
    wfx "$(cl_issues 7)" "[]"
}

# cl_case [TOML] — !7 is ready to merge, and its target's librarian.toml has TOML.
cl_case() {
    mg_ready
    mg_target release%2F1 "$(mg_entry librarian.toml)"
    wfx "$MH_RAW" $'schema_version = 1\n'"${1-$CL_FORBID}"
    cl_texts
}

# cl_held LABEL MATCHED IN — !7 was held for these places, and not merged.
cl_held() { mh_held "$1" "skipped-blocked detail=closes-issue matched=$2 in=$3"; }

# Also replayed by the mutation fragment against a copy without the check.
cl_closes() {
    cl_case
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Closes #12')"
    run_mg
}

test_closing_each_source() {
    cl_closes
    cl_held "a keyword in the description" 1 pr-body
    assert_contains "$OUT" "skipped_blocked=1 human_merge=0" "and counted"
    assert_contains "$ERR" "grp/app!7 would close an issue: pr-body: Closes #12" "stderr has the words"
    run_mg --any-target
    cl_held "--any-target does not override it" 1 pr-body

    cl_case
    wfx "$(mg_ep 7)" "$(cl_mr 'fix #12' '')"
    run_mg
    cl_held "a keyword in the title" 1 pr-title

    cl_case
    wfx "$CL_COMMITS" "[$(cl_commit "$MG_SHA" 'feat: x'),$(cl_commit "$MG_OTHER" 'y\n\nImplements #12')]"
    run_mg
    cl_held "a word of GitLab's in an older commit" 1 "commit:${MG_OTHER:0:12}"

    cl_case
    wfx "$(cl_issues 7)" '[{"id":900,"iid":12},{"id":"PROJ-7"}]'
    run_mg
    cl_held "issues that GitLab would close" 2 "forge:#12,forge:#PROJ-7"

    cl_case
    wfx "$(mg_ep 7)" "$(cl_mr 'fix #12' 'Closes #12')"
    wfx "$CL_COMMITS" "[$(cl_commit "$MG_SHA" 'Closes #12')]"
    wfx "$(cl_issues 7)" '[{"iid":12}]'
    run_mg
    cl_held "all of them" 4 "commit:${MG_SHA:0:12},pr-title,pr-body,forge:#12"
}

test_closing_nothing_to_close() {
    local doc
    cl_case
    run_mg
    assert_exit 0 "$RC" "forbid, and nothing closes an issue -> merged: $ERR"
    assert_contains "$OUT" "detail=merged-by-this-run" "by this run"
    assert_contains "$(mg_calls)" "$CL_COMMITS" "its commits were read"
    assert_contains "$(mg_calls)" "$(cl_issues 7)" "and its issues"
    # An MR created without a description has null.
    doc="$(cl_mr 'feat: x' '')"
    wfx "$(mg_ep 7)" "${doc/\"description\":\"\"/\"description\":null}"
    run_mg
    assert_exit 0 "$RC" "an MR without a description: $ERR"
}

# The MR says "Closes", and every source of it is served: what allows the merge is the
# policy, and it is not paid for with a request.
test_closing_allowed() {
    local toml
    for toml in "" $'[merge]\nclosing_keywords = "allow"\n' $'[merge]\nmethod = "squash"\n'; do
        cl_case "$toml"
        wfx "$(mg_ep 7)" "$(cl_mr 'fix #12' 'Closes #12')"
        wfx "$(cl_issues 7)" '[{"iid":12}]'
        run_mg
        assert_exit 0 "$RC" "'$toml' -> merged as before: $ERR"
        assert_not_contains "$(mg_calls)" "repository/commits" "'$toml': no commit is read"
        assert_not_contains "$(mg_calls)" "closes_issues" "'$toml': nor the issues"
        # Nor does an edit before the merge hold it.
        cl_case "$toml"
        wfx "$(mg_ep 7)" "$(cl_mr 'feat: y' 'Closes #12')" .3
        run_mg
        assert_exit 0 "$RC" "'$toml': an edited MR merges as before: $ERR"
    done
}

# Only the file at the target's tip has a fixture: a read at the MR's sha would be RC=99.
test_closing_reads_the_target() {
    cl_closes
    cl_held "the target's policy" 1 pr-body
    assert_equals "$MH_RAW" "$(command grep librarian.toml "$WF_FX/calls")" "the file is read once, at the target's tip"
}

test_closing_unusable_policy() {
    cl_case $'[merge]\nclosing_keywords = "sometimes"\n'
    run_mg
    mh_held "a value that is not one" "skipped-blocked detail=human-merge-unknown:librarian.toml-unusable"
}

test_closing_with_human_merge() {
    local both
    both="$(mh_toml '"/ci/"')"$'\n'"$CL_FORBID"
    mh_case "$both" "$(mh_d ci/a.yml)"
    cl_texts
    wfx "$(mg_ep 7)" "$(cl_mr 'fix #12' '')"
    run_mg
    mh_held "reserved, and it closes an issue" "human-merge matched=1 paths=ci/a.yml"
    mh_case "$both" "$(mh_d src/a.sh)"
    cl_texts
    wfx "$(mg_ep 7)" "$(cl_mr 'fix #12' '')"
    run_mg
    cl_held "not reserved, and it closes an issue" 1 pr-title
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' '')"
    run_mg
    assert_exit 0 "$RC" "neither -> merged: $ERR"
}

# GitLab answers a range that it cannot resolve with 200 and `[]`.
test_closing_no_commits() {
    local list
    for list in "[]" "[$(cl_commit "$MG_OTHER" 'feat: x')]"; do
        cl_case
        wfx "$CL_COMMITS" "$list"
        run_mg
        assert_exit 9 "$RC" "a list that does not start at the pinned sha -> waiting: $ERR"
        assert_contains "$OUT" "state=waiting detail=closing-check:no-commits-for-this-sha" "and says so"
        assert_not_contains "$(mg_calls)" "--method PUT" "not merged meanwhile"
    done
    # The next poll gets the list, and checks it.
    cl_case
    wfx "$CL_COMMITS" "[]" .1
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "the list arrives without a keyword -> merged: $ERR"
    assert_contains "$OUT" "detail=closing-check:no-commits-for-this-sha" "after one poll without it"
    cl_case
    wfx "$CL_COMMITS" "[$(cl_commit "$MG_SHA" 'Closes #12')]"
    wfx "$CL_COMMITS" "[]" .1
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_contains "$OUT" "detail=closing-check:no-commits-for-this-sha" "one poll without the list"
    cl_held "the list arrives with a keyword" 1 "commit:${MG_SHA:0:12}"
}

# The third read of the MR is the one right before its merge call.
test_closing_edited_before_the_merge() {
    local clean edited where
    clean="$(cl_mr 'feat: x' 'Refs #12')"
    for where in pr-body pr-title; do
        edited="$(cl_mr 'feat: x' 'Closes #12')"
        [ "$where" = pr-body ] || edited="$(cl_mr 'fix #12' 'Refs #12')"
        cl_case
        wfx "$(mg_ep 7)" "$edited"
        wfx "$(mg_ep 7)" "$clean" .1
        wfx "$(mg_ep 7)" "$clean" .2
        run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
        assert_contains "$OUT" "state=waiting detail=mr-text-changed" "the last read sees the edited $where"
        cl_held "the next poll checks it" 1 "$where"
    done
    cl_case
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Refs #12, edited')"
    wfx "$(mg_ep 7)" "$clean" .1
    wfx "$(mg_ep 7)" "$clean" .2
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_exit 0 "$RC" "an edit without a keyword merges on the next poll: $ERR"
    assert_contains "$OUT" "state=waiting detail=mr-text-changed" "after one more check"
}

# The target stops forbidding after an edit was seen: what was read under the old policy
# must not hold the MR.
test_closing_policy_lifted() {
    cl_case $'[merge]\nclosing_keywords = "allow"\n'
    wfx "$MH_RAW" $'schema_version = 1\n'"$CL_FORBID" .1
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Closes #12')"
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Refs #12')" .1
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Refs #12')" .2
    # Ends the run if the second poll does not merge.
    wfx "$(mg_ep 7)" "$(mg_mr closed "$MG_SHA")" .6
    run_waiter merge-when-green.sh --file "$WF_FX/batch" --level 3 --interval 0
    assert_contains "$OUT" "state=waiting detail=mr-text-changed" "the first poll sees the edit"
    assert_exit 0 "$RC" "the next one merges, as the target now allows it: $ERR"
}

test_closing_every_page() {
    local ep="${CL_COMMITS%per_page=*}per_page=2&page=" tree="${MG_TREE_EP%per_page=*}per_page=2&page="
    local row
    row="$(cl_commit "$MG_OTHER" wip)"
    cl_case
    wfx "${tree}1" "[$(mg_entry README),$(mg_entry librarian.toml)]"
    wfx "${tree}2" "[]"
    wfx "$(mg_ep 7)/pipelines?per_page=2&page=1" "[$(mg_pl 72 "$MG_SHA" success refs/merge-requests/7/head)]"
    wfx "glab api projects/grp%2Fapp/pipelines?sha=$MG_SHA&per_page=2&page=1" "[$(mg_pl 71 "$MG_SHA" success)]"
    wfx "$(mg_ep 7)/closes_issues?per_page=2&page=1" '[{"iid":1},{"iid":2}]'
    wfx "$(mg_ep 7)/closes_issues?per_page=2&page=2" '[{"iid":3}]'
    wfx "${ep}1" "[$(cl_commit "$MG_SHA" 'feat: x'),$row]"
    wfx "${ep}2" "[$(cl_commit "$MG_LAND" 'Closes #12')]"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=2 run_mg
    cl_held "a commit and an issue on the second page" 4 "commit:${MG_LAND:0:12},forge:#1,forge:#2,forge:#3"
    wfx "${ep}2" "[$row,$row]"
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=2 LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=2 run_mg
    assert_exit 3 "$RC" "commits still full at the page cap -> 3"
    assert_contains "$ERR" "page cap hit" "and says why"
    wfx "${ep}2" "[$row]"
    wfx "$(mg_ep 7)/closes_issues?per_page=2&page=2" '[{"iid":3},{"iid":4}]'
    LIBRARIAN_CI_WAIT_GITLAB_PAGE_SIZE=2 LIBRARIAN_CI_WAIT_GITLAB_MAX_PAGES=2 run_mg
    assert_exit 3 "$RC" "issues still full at the page cap -> 3"
    assert_contains "$ERR" "page cap hit" "and says why, too"
    assert_not_contains "$(mg_calls)" "--method PUT" "no run merged"
}

test_closing_shown_places() {
    local n=10 rows=""
    while [ "$n" -lt 35 ]; do
        rows="$rows,$(cl_commit "${n}aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" 'Closes #12')"
        n=$((n + 1))
    done
    cl_case
    wfx "$CL_COMMITS" "[$(cl_commit "$MG_SHA" 'feat: x')$rows]"
    run_mg
    assert_contains "$OUT" "detail=closes-issue matched=25 in=commit:10aaaaaaaaaa,commit:11aaaaaaaaaa," "all are counted"
    assert_contains "$OUT" ",commit:29aaaaaaaaaa"$'\n' "and 20 named"
    assert_contains "$ERR" "commit 34aaaaaaaaaa: Closes #12" "stderr has every one"
}

test_closing_batch_goes_on() {
    cl_case
    wfx "$(mg_ep 7)" "$(cl_mr 'fix #12' '')"
    mg_file "grp/app 7 $MG_SHA" "grp/app 8 $MG_SHA2"
    mg_open 8 "$MG_SHA2" success
    wfx "$(mg_ep 8)" "$(cl_mr 'feat: y' '' "$MG_SHA2")"
    wfx "$(mg_put 8 "$MG_SHA2")" "$(mg_mr merged "$MG_SHA2" not_open "$MG_LAND")"
    wfx "${CL_COMMITS/$MG_SHA/$MG_SHA2}" "[$(cl_commit "$MG_SHA2" 'feat: y')]"
    wfx "$(cl_issues 8)" "[]"
    run_mg
    assert_exit 1 "$RC" "one held, one merged -> 1: $ERR"
    assert_contains "$OUT" "mr=7 sha=$MG_SHA state=skipped-blocked detail=closes-issue" "the one that closes an issue is held"
    assert_contains "$OUT" "mr=8 sha=$MG_SHA2 state=merged" "the other merges"
}

# Replayed by 90-mutation.sh: a failed read is never "no keyword".
closing_tool_error_cases() {
    local want="$1" ep
    for ep in "$CL_COMMITS" "$(cl_issues 7)"; do
        cl_case
        wfx "$ep" 1 .rc
        run_mg
        assert_exit "$want" "$RC" "closing: a failed read of ${ep#glab api projects/grp%2Fapp/}"
        assert_not_contains "$(mg_calls)" "--method PUT" "closing: and nothing merged"
    done
}

test_closing_tool_errors() {
    local ep body
    closing_tool_error_cases 3
    while IFS='|' read -r ep body; do
        cl_case
        case "$ep" in
            commits) wfx "$CL_COMMITS" "$body" ;;
            issues) wfx "$(cl_issues 7)" "$body" ;;
            mr) wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA")" ;;
        esac
        run_mg
        assert_exit 3 "$RC" "closing: $ep that is '$body' -> 3: $ERR"
        assert_not_contains "$(mg_calls)" "--method PUT" "closing: $ep '$body': not merged"
    done <<'ROWS'
commits|{"message":"404 Not found"}
commits|[{"id":"0123456789abcdef0123456789abcdef01234567"}]
commits|<html>
issues|{"message":"401 Unauthorized"}
issues|[{}]
mr|without its texts
ROWS
    # Readable until the last read, right before the merge call.
    cl_case
    wfx "$(mg_ep 7)" "$(mg_mr opened "$MG_SHA")"
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Refs #12')" .1
    wfx "$(mg_ep 7)" "$(cl_mr 'feat: x' 'Refs #12')" .2
    run_mg
    assert_exit 3 "$RC" "closing: texts gone at the last read -> 3: $ERR"
    assert_not_contains "$(mg_calls)" "--method PUT" "closing: texts gone at the last read: not merged"
}

# closing-keywords.sh fails after the API reads went well: never "nothing closes".
test_closing_matcher_fails() {
    local m="$WF_SB/mutant-closing" cmd
    mutant_copy "$m"
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    cl_case
    for cmd in match:0 match:1 match:3 policy:0 policy:4; do
        command printf '#!/usr/bin/env bash\n[ "$1" != %s ] || exit %s\nexec "%s" "$@"\n' \
            "${cmd%:*}" "${cmd#*:}" "$WF_SCRIPTS/closing-keywords.sh" >"$m/closing-keywords.sh"
        run_mg
        assert_exit 3 "$RC" "$cmd: not an answer -> 3: $ERR"
        assert_not_contains "$(mg_calls)" "--method PUT" "$cmd: not merged"
    done
    command printf '#!/usr/bin/env bash\n[ "$1" != match ] || { echo closing=found; exit 1; }\nexec "%s" "$@"\n' \
        "$WF_SCRIPTS/closing-keywords.sh" >"$m/closing-keywords.sh"
    run_mg
    assert_exit 3 "$RC" "found, but nothing is named -> 3: $ERR"
    assert_contains "$ERR" "lost what closes an issue" "and says so"
    assert_not_contains "$(mg_calls)" "--method PUT" "and not merged"
    command printf '#!/usr/bin/env bash\n[ "$1" != policy ] || { echo policy=other; exit 0; }\nexec "%s" "$@"\n' \
        "$WF_SCRIPTS/closing-keywords.sh" >"$m/closing-keywords.sh"
    run_mg
    assert_exit 3 "$RC" "a policy it does not know -> 3: $ERR"
    assert_contains "$ERR" "printed an unknown policy: other" "and names it"
    assert_not_contains "$(mg_calls)" "--method PUT" "unknown policy: not merged"
}

# The parser's answers fall short after the API reads went well: never "nothing closes".
# The stub does the real work first, so that no later check can stop the run instead.
test_closing_parser_fails() {
    local m="$WF_SB/mutant-closing-py" cmd does
    mutant_copy "$m"
    # shellcheck disable=SC2034  # read by run_waiter (dynamic scope)
    local WAITERS="$m"
    cl_case
    while IFS='|' read -r cmd does; do
        command cat >"$m/gitlab-merge-paths.py" <<PY
import subprocess, sys
real = [sys.executable, "-I", "$WF_SCRIPTS/gitlab-merge-paths.py", *sys.argv[1:]]
done = subprocess.run(real, stdout=subprocess.PIPE, text=True)
if sys.argv[1] == "$cmd":
    $does
print(done.stdout, end="")
sys.exit(done.returncode)
PY
        run_mg
        assert_exit 3 "$RC" "$cmd: $does -> 3: $ERR"
        assert_not_contains "$(mg_calls)" "--method PUT" "$cmd: $does: not merged"
    done <<'ROWS'
closing|sys.exit(3)
closing|sys.exit(print("commits=2"))
text|sys.exit(3)
text|sys.exit(print("other=1"))
ROWS
}
