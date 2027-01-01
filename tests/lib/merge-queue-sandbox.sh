# shellcheck shell=bash
# Shared sandbox plumbing for the merge-queue.sh test fragments (issue #1489 —
# extracted from tests/validate-merge-queue.sh). Sourced, not executed.
#
# Sourced by tests/validate-merge-queue.sh BEFORE its area fragments under
# tests/merge-queue/. Only helpers used by two or more fragments live here; a
# single-area helper stays in its fragment so this library does not accrete
# single-use code. The glab stub lives here with the other PATH stubs, but the
# python3 its field check needs is probed by tests/merge-queue/60-gitlab.sh,
# the only area that serves a glab answer — so a host without python3 skips the
# GitLab cases and still runs every other one.
#
# MQ and SCRIPT_DIR are defined by the entry point before it sources this file.

SB="$(command mktemp -d)"
trap 'command rm -rf "$SB"' EXIT
STUB_BIN="$SB/bin"
command mkdir -p "$STUB_BIN"

# Isolate git from the developer's config and from any inherited repo env.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export GIT_CONFIG_GLOBAL="$SB/gitconfig" GIT_CONFIG_NOSYSTEM=1
command cat >"$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
    name = mq-test
    email = mq@test.invalid
[commit]
    gpgsign = false
[init]
    defaultBranch = main
[advice]
    detachedHead = false
EOF

# pop_line <file> — print the first line; drop it unless it is the last one
# (so the final state repeats forever, like ci-wait's stub).
command cat >"$STUB_BIN/_pop" <<'STUB'
#!/usr/bin/env bash
f="$1"
[ -f "$f" ] || exit 1
first="$(head -n 1 "$f")"
if [ "$(wc -l <"$f" | tr -d ' ')" -gt 1 ]; then
    tail -n +2 "$f" >"$f.next" && mv "$f.next" "$f"
fi
printf '%s\n' "$first"
STUB

# gh stub. Logs every call. `--jq` expressions are evaluated with real jq
# against canned JSON, so the script's own projection is what runs.
#
# `pr view --json` REJECTS any field real gh does not list, exactly as gh does
# ("Unknown JSON field", exit 1). #1277's stub answered an invented
# `isInMergeQueue` field, so every GitHub arm passed offline while it could
# never succeed live (#1316). GH_PR_VIEW_FIELDS is gh 2.106's `--json` list
# verbatim; a field the script needs that is missing here is the bug report.
command cat >"$STUB_BIN/gh" <<'STUB'
#!/usr/bin/env bash
sb="${MQ_SB:?}"
printf '%s\n' "$*" >>"$sb/gh.log"
# gh >= 2.106 hints on stderr even on success; no parse may read it (#1302).
printf 'hint: use this instead of polling:\n    gh event listen --resource x\n' >&2
GH_PR_VIEW_FIELDS=" additions assignees author autoMergeRequest baseRefName baseRefOid body changedFiles closed closedAt closingIssuesReferences comments commits createdAt deletions files fullDatabaseId headRefName headRefOid headRepository headRepositoryOwner id isCrossRepository isDraft labels latestReviews maintainerCanModify mergeCommit mergeStateStatus mergeable mergedAt mergedBy milestone number potentialMergeCommit projectCards projectItems reactionGroups reviewDecision reviewRequests reviews state statusCheckRollup title updatedAt url "
jqexpr="."
fields=""
prev=""
for a in "$@"; do
    [ "$prev" = "--jq" ] && jqexpr="$a"
    [ "$prev" = "--json" ] && fields="$a"
    prev="$a"
done
case "$1 $2" in
    "pr view")
        for f in $(printf '%s' "$fields" | tr ',' ' '); do
            case "$GH_PR_VIEW_FIELDS" in
                *" $f "*) ;;
                *)
                    printf 'Unknown JSON field: "%s"\n' "$f" >&2
                    exit 1
                    ;;
            esac
        done
        [ -f "$sb/gh_fail" ] && exit 1
        # gh_fail_after: N successful `pr view` reads, then every later one
        # fails — a forge error PART-WAY through a re-read loop.
        if [ -f "$sb/gh_fail_after" ]; then
            n="$(cat "$sb/gh_fail_after")"
            [ "$n" -le 0 ] && exit 1
            printf '%s\n' "$((n - 1))" >"$sb/gh_fail_after"
        fi
        if [ -f "$sb/gh_pr_seq" ]; then
            src="$("$sb/bin/_pop" "$sb/gh_pr_seq")" || exit 1
        else
            src="$(cat "$sb/gh_pr_json")"
        fi
        printf '%s' "$src" | jq -r "$jqexpr"
        ;;
    "pr merge") exit 0 ;;
    "repo view")
        [ -f "$sb/repo_view_fail" ] && exit 1
        # repo_view_out: a successful answer with arbitrary content (e.g. a
        # slash-less slug) — the zero-exit-but-unusable shape.
        if [ -f "$sb/repo_view_out" ]; then cat "$sb/repo_view_out"; else printf 'acme/widgets\n'; fi
        ;;
    "api graphql")
        [ -f "$sb/graphql_fail" ] && exit 1
        case "$*" in
            # the arm read-back's pullRequest query pops one state per call
            *pullRequest*) src="$("$sb/bin/_pop" "$sb/arm_states")" || exit 1 ;;
            *) src="$(cat "$sb/graphql_json")" ;;
        esac
        printf '%s' "$src" | jq -r "$jqexpr"
        ;;
    # delivery-policy.sh's two reads (#1386); without the file, gh fails
    "api --paginate") cat "$sb/rules_api" 2>/dev/null || exit 1 ;;
    "api repos/{owner}/{repo}") cat "$sb/repo_api" 2>/dev/null || exit 1 ;;
    *) exit 1 ;;
esac
STUB

# glab stub: `api projects/:id/merge_requests/N` pops $SB/glab_mr (one JSON per
# line), `api projects/:id` reads $SB/glab_project, `mr merge` just logs.
#
# Each answer is checked against tests/lib/glab-api-fields.tsv by the shared
# tests/lib/glab-fields.sh before it is served (#1479, as #1324 did for
# ci-wait-gitlab): a fixture key real GitLab does not return is REFUSED — exit 1
# plus a line in $SB/field-violations. reset_logs never clears that file and
# assert_no_field_violations reads it, so a refusal cannot be what makes a
# failure-expecting case (exit 3, probe=failed) pass. Only the cases that TEST
# the refusal set MQ_VIOLATIONS, routing their expected lines to a private file
# so they never touch (and so never wipe) the shared one.
command cat >"$STUB_BIN/glab" <<'STUB'
#!/usr/bin/env bash
sb="${MQ_SB:?}"
viol="${MQ_VIOLATIONS:-$sb/field-violations}"
printf '%s\n' "$*" >>"$sb/glab.log"
# serve EP SRC — check SRC's keys against EP's measured row, then print it.
serve() {
    # An unset/unreadable lib is a recorded crash too — a bare `:?` would exit 1,
    # which merge-queue.sh reads as an ordinary glab failure.
    [ -r "${MQ_FIELDS_LIB:-}" ] || {
        echo "$1 [-]: <field check crashed> MQ_FIELDS_LIB unset or unreadable" >>"$viol"
        echo "stub: MQ_FIELDS_LIB unset or unreadable" >&2
        exit 70
    }
    # shellcheck source=tests/lib/glab-fields.sh
    . "$MQ_FIELDS_LIB"
    local kind bad
    kind="$(glab_field_kind "$1")"
    bad="$(glab_field_check "${MQ_FIELDS:?}" "$kind" "$2")" || {
        echo "$1 [$kind]: <field check crashed>" >>"$viol"
        echo "stub: field check crashed for $1" >&2
        exit 70
    }
    if [ -n "$bad" ]; then
        echo "$1 [$kind]: $bad" >>"$viol"
        echo "stub: field(s) '$bad' not returned by real GitLab for $kind (tests/lib/glab-api-fields.tsv)" >&2
        exit 1
    fi
    cat "$2"
}
case "$1 $2" in
    # An empty list has no fields to check.
    "api projects/:id/merge_requests/"*/closes_issues) echo '[]' ;;
    "api projects/:id/merge_requests/"*)
        "$sb/bin/_pop" "$sb/glab_mr" >"$sb/glab_mr.served" || exit 1
        serve "$2" "$sb/glab_mr.served"
        ;;
    "api projects/:id")
        [ -f "$sb/glab_project" ] || exit 1
        serve "$2" "$sb/glab_project"
        ;;
    "mr merge") exit 0 ;;
    *) exit 1 ;;
esac
STUB
# sleep stub: logs its argument, then execs the real sleep (same pid, so the
# lock tests' `sleep 30 &` owner pids are unaffected). With MQ_SLEEP_NOEXEC=1
# it only logs, so a test can configure a NON-zero interval and assert that
# exact value reached $SLEEP without waiting for it.
command cat >"$STUB_BIN/sleep" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${MQ_SB:?}/sleep.log"
[ "${MQ_SLEEP_NOEXEC:-}" = 1 ] && exit 0
for d in /bin /usr/bin; do
    [ -x "$d/sleep" ] && exec "$d/sleep" "$@"
done
exit 1
STUB
command chmod +x "$STUB_BIN"/*

export MQ_SB="$SB"
export MQ_FIELDS="$SCRIPT_DIR/lib/glab-api-fields.tsv"
export MQ_FIELDS_LIB="$SCRIPT_DIR/lib/glab-fields.sh"
# No real sleeping between UNKNOWN re-reads; the poll COUNT is still asserted.
export MERGE_QUEUE_UNKNOWN_SLEEP=0
export PATH="$STUB_BIN:$PATH"

reset_logs() {
    command rm -f "$SB/gh.log" "$SB/glab.log" "$SB/gh_fail" "$SB/graphql_fail" \
        "$SB/glab_project" "$SB/gh_pr_seq" "$SB/repo_view_fail" "$SB/sleep.log" \
        "$SB/repo_view_out" "$SB/gh_fail_after"
    : >"$SB/gh.log"
    : >"$SB/glab.log"
}

mq() { "$MQ" "$@"; }

# mq_arm ARGS… — `arm` in a repo whose base has no human-merge paths, or those that
# arm_repo was given.
ARM_REPO="$SB/arm-repo"
mq_arm() { (cd "$ARM_REPO" && CLAUDE_CONFIG_DIR="$SB/no-config" mq arm "$@" --base origin/main); }

# arm_repo [TOML] — (re)create that repo: origin/main holds TOML as librarian.toml, and
# HEAD changes gate.sh.
# shellcheck disable=SC2120 # tests/merge-queue/50-arm.sh passes the TOML
arm_repo() {
    command rm -rf "$ARM_REPO"
    command git init -q "$ARM_REPO"
    printf 'x\n' >"$ARM_REPO/README"
    [ $# -eq 0 ] || printf '%b' "$1" >"$ARM_REPO/librarian.toml"
    command git -C "${ARM_REPO:?}" add -A
    command git -C "${ARM_REPO:?}" commit -q -m base
    command git -C "${ARM_REPO:?}" update-ref refs/remotes/origin/main HEAD
    printf 'x\n' >"$ARM_REPO/gate.sh"
    command git -C "${ARM_REPO:?}" add -A
    command git -C "${ARM_REPO:?}" commit -q -m change
}
arm_repo

# kv <output> <key> — the value of key= in key=value output.
kv() {
    printf '%s\n' "$1" | command awk -F= -v k="$2" '$1 == k { sub(/^[^=]*=/, ""); print; exit }'
}
