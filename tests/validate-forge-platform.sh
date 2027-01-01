#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/forge-platform.sh (#1471): the ONE
# gh/glab detector every workflow script sources.
#
# Before #1471 four scripts each kept a copy of the rule, and three of them
# matched `gitlab.` against the WHOLE remote URL, so a GitHub repo whose PATH
# held `gitlab.` (github.com/o/gitlab.tools) sent its labels to glab while its
# CI wait went to gh. This suite pins the rule twice:
#
#   * the detector itself, table-driven over every URL spelling git accepts
#     (https, scp-like, ssh://, user@host, :port), plus the remote-selection
#     rules (origin by name, first `git remote -v` line, zero remotes);
#   * every CONSUMER, run end to end with BOTH a gh and a glab stub on PATH, so
#     a consumer that regains its own copy picks the wrong forge visibly rather
#     than exiting 77 on a missing CLI. Which stub ran is read from a call log.
#
# A structural assertion closes the loop: no other `gitlab.` forge match may
# appear under plugins/workflow/scripts.
#
# Pure bash + coreutils via the `command` builtin. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPTS="$REPO_ROOT/plugins/workflow/scripts"
FP="$SCRIPTS/forge-platform.sh"

# shellcheck source=tests/lib/harness.sh
. "$SCRIPT_DIR/lib/harness.sh"

REAL_BASH="$(command -v bash)"
SB="$(command mktemp -d)"
trap 'command rm -rf "$SB"' EXIT

# Scrub the caller's git env (a hook or a worktree session exports GIT_DIR) and
# make config hermetic, so the fixture repo — not the developer's — answers.
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_CEILING_DIRECTORIES)
GIT_HERMETIC=(GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null)

# hgit ARGS... — git with the scrubbed, hermetic env.
hgit() {
    command env -uBASH_ENV "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" git "$@"
}

# mk_repo NAME=URL... — a fresh sandbox repo carrying exactly those remotes
# (none at all when called bare); prints its path. The remote count is pinned so
# a silently failed setup can never pass as the gh default.
mk_repo() {
    local d pair got
    d="$(command mktemp -d "$SB/repo.XXXXXX")"
    hgit -C "${d:?}" init -q
    for pair in "$@"; do
        hgit -C "${d:?}" remote add "${pair%%=*}" "${pair#*=}"
    done
    got="$(hgit -C "${d:?}" remote | command wc -l)"
    assert_equals "$#" "$((got))" "fixture repo carries exactly $# remote(s)" >&2
    command printf '%s' "$d"
}

# detect_in DIR — run fp_detect from DIR in a clean subshell.
detect_in() {
    (cd "$1" && command env -uBASH_ENV "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" \
        "GIT_CEILING_DIRECTORIES=$SB" "$REAL_BASH" -c '. "$1"; fp_detect' _ "$FP")
}

# The URL table: <expected> <url>. Every GitHub row carries `gitlab.` in its
# PATH — the #1450 misroute — and every GitLab row spells the host a different
# way, including user@ and :port.
URL_TABLE="gh https://github.com/o/gitlab.tools
gh https://github.com/gitlab.org/r.git
gh git@github.com:o/gitlab.js.git
gh ssh://git@github.com/o/gitlab.tools.git
gh ssh://git@github.com:22/gitlab.example.com/r.git
gh https://user@github.com/o/gitlab.tools.git
gh https://ghe.acme.io/o/gitlab.r.git
glab https://gitlab.com/o/r.git
glab git@gitlab.com:o/r.git
glab ssh://git@gitlab.example.com:2222/o/r.git
glab https://user@gitlab.example.com:8443/o/r.git
glab https://user:p@ss@gitlab.example.com/o/r.git
glab gitlab.example.com:o/r.git
glab ssh://gitlab.acme.io/o/r.git"

test_remote_host_table() {
    local url want
    while IFS=' ' read -r want url; do
        [ -n "$url" ] || continue
        case "$want" in
            gh) assert_not_contains "$("$REAL_BASH" -c '. "$1"; fp_remote_host "$2"' _ "$FP" "$url")" \
                "gitlab." "host of $url excludes its path" ;;
            glab) assert_contains "$("$REAL_BASH" -c '. "$1"; fp_remote_host "$2"' _ "$FP" "$url")" \
                "gitlab." "host of $url is the GitLab host" ;;
        esac
    done <<EOF
$URL_TABLE
EOF
    assert_equals "gitlab.example.com" \
        "$("$REAL_BASH" -c '. "$1"; fp_remote_host "$2"' _ "$FP" "ssh://git@gitlab.example.com:2222/o/r.git")" \
        "ssh://user@host:port: the port and user are stripped"
    assert_equals "" "$("$REAL_BASH" -c '. "$1"; fp_remote_host ""' _ "$FP")" "no URL: no host"
}

test_detect_table() {
    local url want repo
    while IFS=' ' read -r want url; do
        [ -n "$url" ] || continue
        repo="$(mk_repo "origin=$url")"
        assert_equals "$want" "$(detect_in "$repo")" "origin $url -> $want"
    done <<EOF
$URL_TABLE
EOF
}

test_remote_selection() {
    local repo
    repo="$(mk_repo)"
    assert_equals "gh" "$(detect_in "$repo")" "zero remotes -> gh"
    assert_equals "gh" "$(detect_in "$SB")" "not a git repo -> gh"
    # `git remote -v` sorts `aaa` first; origin must still decide (#1311).
    repo="$(mk_repo "aaa=https://github.com/o/r.git" "origin=git@gitlab.example.com:o/r.git")"
    assert_equals "glab" "$(detect_in "$repo")" "origin beats an earlier-sorted GitHub mirror"
    repo="$(mk_repo "aaa=https://gitlab.com/o/r.git" "origin=https://github.com/o/gitlab.tools")"
    assert_equals "gh" "$(detect_in "$repo")" "origin beats an earlier-sorted GitLab mirror"
    # No origin: the first `git remote -v` line's URL field decides.
    repo="$(mk_repo "zzz=https://github.com/o/r.git" "aaa=ssh://git@gitlab.example.com:2222/o/r.git")"
    assert_equals "glab" "$(detect_in "$repo")" "no origin: the first-sorted remote decides (glab)"
    repo="$(mk_repo "zzz=https://gitlab.com/o/r.git" "aaa=git@github.com:o/gitlab.js.git")"
    assert_equals "gh" "$(detect_in "$repo")" "no origin: the first-sorted remote decides (gh, path gitlab.)"
}

# --- consumers ----------------------------------------------------------------

# Stubs for gh and glab that append their own name to $SB/calls and fail, so a
# consumer stops at its first forge call. The log, not the exit code, says
# which forge the consumer picked.
STUBS="$SB/bin"
command mkdir -p "$STUBS"
for _cli in gh glab; do
    command printf '#!/usr/bin/env sh\nprintf "%s\\n" >>"%s/calls"\nexit 1\n' "$_cli" "$SB" >"$STUBS/$_cli"
    command chmod +x "$STUBS/$_cli"
done

# run_consumer DIR SCRIPT ARGS... — run a consumer from DIR with both stubs;
# sets CALLED (first forge stub that ran, or "none") and ERR (stderr).
run_consumer() {
    local dir="$1" script="$2"
    shift 2
    command rm -f "$SB/calls"
    (cd "$dir" && command env -uBASH_ENV "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" \
        "GIT_CEILING_DIRECTORIES=$SB" "PATH=$STUBS:$PATH" \
        LIBRARIAN_CI_WAIT_TIMEOUT=1 LIBRARIAN_CI_WAIT_POLL_TIMEOUT=5 \
        "$REAL_BASH" "$SCRIPTS/$script" "$@") >/dev/null 2>"$SB/err" || true
    ERR="$(command cat "$SB/err")"
    if [ -s "$SB/calls" ]; then
        CALLED="$(command head -n1 "$SB/calls")"
    else
        CALLED="none"
    fi
}

# consumer_cases DIR — the one forge call each consumer makes first.
CONSUMERS="label-transition.sh set 1 --add status/x
premise-check.sh exists --title probe
merge-queue.sh classify 5
ci-wait.sh 7 --level 3 --interval 0"

test_consumers_agree() {
    local want url repo line script args
    for want_url in "gh=https://github.com/o/gitlab.tools" \
        "gh=git@github.com:o/gitlab.js.git" \
        "gh=ssh://git@github.com/o/gitlab.tools.git" \
        "glab=https://gitlab.com/o/r.git" \
        "glab=git@gitlab.example.com:o/r.git" \
        "glab=ssh://git@gitlab.example.com:2222/o/r.git" \
        "glab=multi:aaa=https://github.com/o/r.git origin=git@gitlab.example.com:o/r.git" \
        "gh=multi:aaa=https://gitlab.com/o/r.git origin=https://github.com/o/gitlab.tools" \
        "glab=multi:zzz=https://github.com/o/r.git aaa=https://gitlab.com/o/r.git" \
        "gh=multi:zzz=https://gitlab.com/o/r.git aaa=git@github.com:o/gitlab.js.git"; do
        want="${want_url%%=*}"
        url="${want_url#*=}"
        case "$url" in
            multi:*) # remote-selection rows: NAME=URL pairs after `multi:`
                # shellcheck disable=SC2086 # the pairs split on purpose
                repo="$(mk_repo ${url#multi:})"
                ;;
            *) repo="$(mk_repo "origin=$url")" ;;
        esac
        while IFS= read -r line; do
            script="${line%% *}"
            args="${line#* }"
            # shellcheck disable=SC2086 # the argument list splits on purpose
            run_consumer "$repo" "$script" $args
            assert_equals "$want" "$CALLED" "$script with origin $url calls $want"
        done <<EOF
$CONSUMERS
EOF
    done
}

# merge-queue keeps the gh default for an unrecognised host, but says so on
# stderr — a self-hosted GitLab whose host lacks `gitlab.` is otherwise silent.
# No remote at all is still a usage error: there is nothing to merge against.
test_merge_queue_unrecognised_host_is_named() {
    local repo
    repo="$(mk_repo "origin=https://code.acme.io/o/r.git")"
    run_consumer "$repo" merge-queue.sh classify 5
    assert_equals "gh" "$CALLED" "merge-queue: an unrecognised host assumes GitHub"
    assert_contains "$ERR" "merge-queue: unrecognised forge host code.acme.io; assuming GitHub (gh)" \
        "merge-queue: the assumption is named on stderr"
    # A crafted remote cannot write terminal escapes through the note.
    repo="$(mk_repo "origin=https://code$(command printf '\033')[31m.acme.io/o/r.git")"
    run_consumer "$repo" merge-queue.sh classify 5
    assert_contains "$ERR" "unrecognised forge host code?[31m.acme.io" "merge-queue: control bytes in the host are replaced"
    assert_not_contains "$ERR" "$(command printf '\033')" "merge-queue: no raw ESC reaches stderr"
    repo="$(mk_repo "origin=git@github.com:o/gitlab.js.git")"
    run_consumer "$repo" merge-queue.sh classify 5
    assert_not_contains "$ERR" "unrecognised forge host" "merge-queue: github.com is recognised, no note"
    repo="$(mk_repo "origin=https://ghe.acme.io/o/r.git")"
    run_consumer "$repo" merge-queue.sh classify 5
    assert_not_contains "$ERR" "unrecognised forge host" "merge-queue: a ghe. host is recognised, no note"
    repo="$(mk_repo "origin=git@gitlab.example.com:o/r.git")"
    run_consumer "$repo" merge-queue.sh classify 5
    assert_not_contains "$ERR" "unrecognised forge host" "merge-queue: a gitlab. host is recognised, no note"
    repo="$(mk_repo)"
    run_consumer "$repo" merge-queue.sh classify 5
    assert_equals "none" "$CALLED" "merge-queue: zero remotes calls no forge"
    assert_contains "$ERR" "cannot detect platform: no git remote" "merge-queue: zero remotes is a named usage error"
    local rc=0
    (cd "$repo" && command env -uBASH_ENV "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" \
        "GIT_CEILING_DIRECTORIES=$SB" "PATH=$STUBS:$PATH" \
        "$REAL_BASH" "$SCRIPTS/merge-queue.sh" classify 5) >/dev/null 2>&1 || rc=$?
    assert_equals "2" "$rc" "merge-queue: zero remotes exits 2"
}

# Exactly one forge detector: no other script may match `gitlab.` as a forge.
# worktree-new.sh's credential-helper table is the one sanctioned exception —
# it picks a credential helper with anchored arms and no default, not a forge.
test_no_other_detector_copy() {
    local hits
    # A case arm spelled `*gitlab.*)`, `*gitlab.com* |` or `gitlab.* |`, on a
    # non-comment line.
    hits="$(cd "$SCRIPTS" && command grep -n -E '(\*gitlab\.|gitlab\.\*[[:space:]]*[|)])' -- *.sh |
        command grep -v -E '^[^:]+:[0-9]+:[[:space:]]*#' |
        command grep -v -E '^(forge-platform|worktree-new)\.sh:' || true)"
    assert_equals "" "$hits" "no gitlab. forge match outside forge-platform.sh (and worktree-new's cred table)"
    # Non-vacuity: the pattern does find the detector it exempts.
    hits="$(command grep -c -E '\*gitlab\.\*\)' "$FP" || true)"
    assert_equals "1" "$hits" "the structural pattern matches forge-platform.sh's own arm"
}

run_test test_remote_host_table "fp_remote_host: the host of every URL spelling, never its path"
run_test test_detect_table "fp_detect: gitlab. in a GitHub PATH stays gh; a GitLab HOST is glab in every form"
run_test test_remote_selection "fp_detect: origin by name, first remote -v line, zero remotes -> gh"
run_test test_consumers_agree "every consumer picks the same forge as the detector"
run_test test_merge_queue_unrecognised_host_is_named "merge-queue: unrecognised host -> gh with a stderr note; no remote -> exit 2"
run_test test_no_other_detector_copy "no other gitlab. forge detector under plugins/workflow/scripts"

generate_report
