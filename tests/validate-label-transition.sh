#!/usr/bin/env bash
# Coverage for plugins/workflow/scripts/label-transition.sh (issues #636, #921).
#
# THE ONE PROPERTY THIS SUITE EXISTS FOR: a FAILED add must not remove the
# existing status label. On #636 the add and the remove rode in one
# `gh issue edit` call, the add failed on a label that did not exist, and the
# whole call failed — leaving the issue with NO status label and briefly
# re-selectable by another golem while its work was still in flight.
#
# WHY THE FIXTURE USES A LABEL THAT DOES NOT EXIST, AND WHY THAT IS THE WHOLE
# POINT. #921 also CREATED the two missing labels, so a test that exercised a
# real label would now pass whether or not the ordering is correct — it would
# assert nothing about the defect, because the add would simply succeed. The
# discriminating input is a label the stub REFUSES. Every failure-path case
# below therefore targets `status/does-not-exist`, a name deliberately chosen so
# that no future `gh label create` can heal it into a tautology.
#
# HOW THE STUB WORKS. `plant_label_stub` writes a fake `gh`/`glab` onto a
# sandbox PATH. It mimics the real CLI's contract in the one respect that
# matters — a label outside its known vocabulary fails the call — and APPENDS
# every invocation to a call log. The log is what the assertions read, so the
# suite can distinguish "the remove was never issued" from "the remove was
# issued and happened to no-op", which an exit code alone cannot.
#
# THE SUCCESS PATH IS ASSERTED TOO. Without it the suite would pass against a
# script that never removes anything at all — a trivially "safe" implementation
# that breaks every real transition. Pinning both directions is what makes the
# failure-path assertion meaningful rather than vacuous.
#
# Pure bash + coreutils via the `command` builtin. bash-3.2 clean, BSD-regex
# clean. Uses the shared harness assertions.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
LT="$REPO_ROOT/plugins/workflow/scripts/label-transition.sh"

# shellcheck source=tests/lib/harness.sh
. "$SCRIPT_DIR/lib/harness.sh"

REAL_BASH="$(command -v bash)"

# --- Fixtures ---------------------------------------------------------------

# plant_label_stub <sandbox> <cli-name> <known-labels...>
# Write a fake gh/glab that fails any label outside <known-labels> and logs every
# call to $sandbox/calls.log (one line per invocation, verbatim argv).
#
# FIDELITY BOUNDARY, stated so nobody mistakes this for a gh emulator. The stub
# models ONE property: a call naming an unknown label exits non-zero. That is
# sufficient here because label-transition.sh only ever issues SINGLE-label
# calls, so the stub is never handed the combined form. Real `gh`'s behavior on
# a COMBINED call is worse than a clean failure — measured on #921, it applies
# the remove and then fails the add, leaving no status label — which is the
# defect being fixed, and it is verified against the live API rather than here
# (a stub asserting it would only be re-checking the stub).
plant_label_stub() {
    _sb="$1"
    _cli="$2"
    shift 2
    _known="$*"

    command mkdir -p "$_sb/bin"
    {
        command echo '#!/usr/bin/env bash'
        command echo '# Test stub: mimic gh/glab label validation + log every call.'
        command echo "KNOWN='$_known'"
        command echo "LOG='$_sb/calls.log'"
        command cat <<'STUB'
printf '%s\n' "$*" >>"$LOG"

# Find the label argument: the token after --add-label/--remove-label/--label/--unlabel.
label=""
prev=""
for tok in "$@"; do
    case "$prev" in
        --add-label | --remove-label | --label | --unlabel) label="$tok"; break ;;
    esac
    prev="$tok"
done

[ -n "$label" ] || exit 0

for k in $KNOWN; do
    [ "$k" = "$label" ] && exit 0
done

printf "could not add label: '%s' not found\n" "$label" >&2
exit 1
STUB
    } >"$_sb/bin/$_cli"
    command chmod +x "$_sb/bin/$_cli"
}

# run_lt <sandbox> <args...> — invoke label-transition.sh with the stub on PATH.
# -uBASH_ENV for the reason tests/golem-scripts/110-tracks-runbook.sh
# documents: in the devcontainer BASH_ENV points at /etc/bash_env, whose
# /etc/bashrc.d/ scripts hard-RESET $PATH — which would shadow the stub and let
# a real `gh` answer instead. Without this the suite would silently test nothing.
run_lt() {
    _sb="$1"
    shift
    RUN_OUT="$(command env -uBASH_ENV "PATH=$_sb/bin:$PATH" \
        "$REAL_BASH" "$LT" "$@" 2>&1)" && RUN_RC=0 || RUN_RC=$?
}

new_sandbox() {
    command mktemp -d "${TMPDIR:-/tmp}/lt-test.XXXXXX"
}

calls_log() {
    command cat "$1/calls.log" 2>/dev/null || true
}

# --- Cases: the failure path (the #636 defect) ------------------------------

# A failed ADD must leave the existing label alone. This is AC3.
test_failed_add_does_not_remove() {
    local sb
    sb="$(new_sandbox)"
    plant_label_stub "$sb" gh status/in-progress status/pr-pending

    run_lt "$sb" set 636 --add status/does-not-exist \
        --remove status/in-progress --platform gh

    assert_equals "1" "$RUN_RC" "A failed add exits 1"

    local log
    log="$(calls_log "$sb")"
    assert_contains "$log" "--add-label status/does-not-exist" \
        "The add was attempted"
    # THE assertion: the remove must never have been issued.
    assert_not_contains "$log" "--remove-label" \
        "A failed add must NOT issue the remove (#636 double-dispatch window)"
    assert_contains "$RUN_OUT" "was NOT removed" \
        "The operator is told the old label survived"

    command rm -rf "$sb"
}

# The GitLab arm carries the identical defect and the identical fix.
test_failed_add_does_not_unlabel_gitlab() {
    local sb
    sb="$(new_sandbox)"
    plant_label_stub "$sb" glab status/in-progress status/pr-pending

    run_lt "$sb" set 636 --add status/does-not-exist \
        --remove status/in-progress --platform glab

    assert_equals "1" "$RUN_RC" "A failed glab add exits 1"
    assert_not_contains "$(calls_log "$sb")" "--unlabel" \
        "A failed glab add must NOT issue the unlabel"

    command rm -rf "$sb"
}

# --- Cases: the success path (keeps the above from being vacuous) -----------

test_successful_add_then_removes() {
    local sb
    sb="$(new_sandbox)"
    plant_label_stub "$sb" gh status/in-progress status/pr-pending

    run_lt "$sb" set 921 --add status/pr-pending \
        --remove status/in-progress --platform gh

    assert_equals "0" "$RUN_RC" "A valid transition exits 0"

    local log
    log="$(calls_log "$sb")"
    assert_contains "$log" "--add-label status/pr-pending" "The add landed"
    assert_contains "$log" "--remove-label status/in-progress" \
        "The remove followed a successful add"

    command rm -rf "$sb"
}

# Order matters, not just presence: add must be the FIRST call.
test_add_precedes_remove() {
    local sb first
    sb="$(new_sandbox)"
    plant_label_stub "$sb" gh status/in-progress status/pr-pending

    run_lt "$sb" set 921 --add status/pr-pending \
        --remove status/in-progress --platform gh

    first="$(command head -n1 "$sb/calls.log" 2>/dev/null || true)"
    assert_contains "$first" "--add-label" \
        "The ADD is the first call issued, not the remove"

    command rm -rf "$sb"
}

# --- Cases: the stuck-label direction ---------------------------------------

# A failed REMOVE after a successful add is the SAFE failure: both labels
# present, issue still un-selectable. It must be reported (exit 3), not silent.
test_failed_remove_reports_stuck_label() {
    local sb
    sb="$(new_sandbox)"
    # pr-pending is addable; the remove target is not in the vocabulary.
    plant_label_stub "$sb" gh status/pr-pending

    run_lt "$sb" set 921 --add status/pr-pending \
        --remove status/gone-from-repo --platform gh

    assert_equals "3" "$RUN_RC" "A failed remove after a good add exits 3"
    assert_contains "$RUN_OUT" "BOTH labels" \
        "The operator is told the issue carries both labels"

    command rm -rf "$sb"
}

# --- Cases: fail-loud on an absent CLI --------------------------------------

# An absent gh must never read as a completed transition.
test_absent_cli_exits_77() {
    local sb
    sb="$(new_sandbox)"
    command mkdir -p "$sb/bin" # empty: no gh anywhere on PATH

    RUN_OUT="$(command env -uBASH_ENV "PATH=$sb/bin" \
        "$REAL_BASH" "$LT" set 921 --add status/pr-pending \
        --remove status/in-progress --platform gh 2>&1)" && RUN_RC=0 || RUN_RC=$?

    assert_equals "77" "$RUN_RC" "An absent CLI exits the 77 sentinel, not 0"
    assert_contains "$RUN_OUT" "not found on PATH" "The absence is reported"

    command rm -rf "$sb"
}

# --- Cases: usage errors fail loud ------------------------------------------

test_usage_errors_exit_2() {
    local sb
    sb="$(new_sandbox)"
    plant_label_stub "$sb" gh status/in-progress

    run_lt "$sb" set 921 --platform gh
    assert_equals "2" "$RUN_RC" "Neither --add nor --remove is a usage error"

    run_lt "$sb" set 007 --add status/in-progress --platform gh
    assert_equals "2" "$RUN_RC" "A leading-zero issue number is rejected"

    run_lt "$sb" set 921 --add --remove --platform gh
    assert_equals "2" "$RUN_RC" "A swallowed flag value is rejected"

    command rm -rf "$sb"
}

# --- Cases: platform autodetection (#1311) ----------------------------------

# Git vars a parent git process (a hook, a worktree session) may export. Any of
# them would make the sandbox's `git remote` read the CALLING repo instead.
GIT_SCRUB=(GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_CEILING_DIRECTORIES)

# Hermetic git config: a host `url.<base>.insteadOf` rewrite in ~/.gitconfig or
# the system config would change the URL the detector sees, making the verdict
# depend on the developer's machine rather than on the fixture.
GIT_HERMETIC=(GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null)

# make_remote_repo <sandbox> <name=url>... — a sandbox repo carrying exactly
# those remotes. Echoes nothing; the repo is <sandbox>/repo.
make_remote_repo() {
    _sb="$1"
    shift
    command mkdir -p "$_sb/repo"
    command env "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" git -C "$_sb/repo" init -q
    # The repo must exist IN the sandbox. Without this a failed init reads as
    # "0 remotes" below, which the zero-remote case would accept vacuously.
    # A directory test, not a `rev-parse --absolute-git-dir` string compare: git
    # resolves symlinks, and macOS's $TMPDIR (/var -> /private/var) would fail
    # the compare on a repo that initialised fine.
    _gd=false
    [ -d "$_sb/repo/.git" ] && _gd=true
    assert_equals "true" "$_gd" "Sandbox repo initialised inside the sandbox"
    for _pair in "$@"; do
        command env "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" \
            git -C "$_sb/repo" remote add "${_pair%%=*}" "${_pair#*=}"
    done
    # Fixture integrity: a setup that silently failed leaves no remotes, and the
    # detector then defaults to gh — exactly what the gh-expecting cases assert.
    # Pin the remote count so such a case can never pass on a broken fixture.
    _got="$(command env "${GIT_SCRUB[@]/#/-u}" "${GIT_HERMETIC[@]}" \
        git -C "$_sb/repo" remote 2>/dev/null | command wc -l)"
    assert_equals "$#" "$((_got))" "Sandbox repo carries exactly the fixture's $# remote(s)"
}

# run_lt_detect <sandbox> — run an add WITHOUT --platform, from inside the
# sandbox repo, with BOTH stubs planted. Which stub answered is read from the
# argv shape in the shared call log: gh is `issue edit … --add-label`, glab is
# `issue update … --label`. Planting both is what makes a wrong pick visible —
# with only the right stub present, a wrong pick would surface as exit 77
# rather than as the wrong forge.
run_lt_detect() {
    _sb="$1"
    plant_label_stub "$_sb" gh status/pr-pending
    plant_label_stub "$_sb" glab status/pr-pending
    RUN_OUT="$(cd "$_sb/repo" && command env -uBASH_ENV "${GIT_SCRUB[@]/#/-u}" \
        "${GIT_HERMETIC[@]}" "GIT_CEILING_DIRECTORIES=$_sb" \
        "PATH=$_sb/bin:$PATH" "$REAL_BASH" "$LT" set 1311 \
        --add status/pr-pending 2>&1)" && RUN_RC=0 || RUN_RC=$?
}

# THE #1311 case: `git remote -v` lists `github` before `origin`, so the old
# first-line read picked gh for a GitLab-origin repo with a GitHub mirror.
test_detect_prefers_origin_over_sorted_first_remote() {
    local sb log
    sb="$(new_sandbox)"
    make_remote_repo "$sb" \
        "github=git@github.com:example/mirror.git" \
        "origin=git@gitlab.example.org:example/project.git"

    run_lt_detect "$sb"

    assert_equals "0" "$RUN_RC" "The autodetected add exits 0"
    log="$(calls_log "$sb")"
    assert_contains "$log" "issue update 1311 --label status/pr-pending" \
        "A GitLab origin is detected as glab despite a github mirror sorting first"
    assert_not_contains "$log" "issue edit" \
        "gh is never called for a GitLab origin"

    command rm -rf "$sb"
}

# The inverse — a gitlab mirror sorting ahead of a GitHub origin — pins that
# the fix reads origin, rather than merely preferring glab whenever one appears.
test_detect_github_origin_with_gitlab_mirror() {
    local sb log
    sb="$(new_sandbox)"
    make_remote_repo "$sb" \
        "gitlab=git@gitlab.com:example/mirror.git" \
        "origin=git@github.com:example/project.git"

    run_lt_detect "$sb"

    assert_equals "0" "$RUN_RC" "The autodetected add exits 0"
    log="$(calls_log "$sb")"
    assert_contains "$log" "issue edit 1311 --add-label status/pr-pending" \
        "A GitHub origin is detected as gh despite a gitlab mirror sorting first"
    assert_not_contains "$log" "issue update" \
        "glab is never called for a GitHub origin"

    command rm -rf "$sb"
}

# No origin at all: the fallback reads the FIRST `git remote -v` line, which is
# the alphabetically-first remote. Two remotes on different forges, in both
# sort orders, pin "first" — a single remote would pass a last-line or
# any-line-matches read just as well, and would not catch the fallback being
# deleted to an always-gh default in the gh-first order either.
test_detect_falls_back_to_first_remote_without_origin() {
    local sb
    sb="$(new_sandbox)"
    make_remote_repo "$sb" \
        "aaa=https://gitlab.com/example/project.git" \
        "zzz=git@github.com:example/project.git"
    run_lt_detect "$sb"
    assert_equals "0" "$RUN_RC" "The autodetected add exits 0 (gitlab first)"
    assert_contains "$(calls_log "$sb")" "issue update 1311 --label" \
        "With no origin, the first-sorted gitlab remote decides: glab"
    assert_not_contains "$(calls_log "$sb")" "issue edit" \
        "gh is never called when the first-sorted remote is gitlab"
    command rm -rf "$sb"

    sb="$(new_sandbox)"
    make_remote_repo "$sb" \
        "aaa=git@github.com:example/project.git" \
        "zzz=https://gitlab.com/example/project.git"
    run_lt_detect "$sb"
    assert_equals "0" "$RUN_RC" "The autodetected add exits 0 (github first)"
    assert_contains "$(calls_log "$sb")" "issue edit 1311 --add-label" \
        "With no origin, the first-sorted github remote decides: gh"
    assert_not_contains "$(calls_log "$sb")" "issue update" \
        "glab is never called when the first-sorted remote is github"
    command rm -rf "$sb"
}

# A NON-EMPTY origin is final even when its host matches no forge: a
# self-hosted origin falls to the gh default rather than deferring to a
# recognised mirror. Pins the fallback condition as "origin absent", not
# "origin unrecognised".
test_detect_unrecognised_origin_is_final() {
    local sb
    sb="$(new_sandbox)"
    make_remote_repo "$sb" \
        "gitlab=https://gitlab.com/example/mirror.git" \
        "origin=git@git.corp.example:example/project.git"
    run_lt_detect "$sb"
    assert_equals "0" "$RUN_RC" "The autodetected add exits 0"
    assert_contains "$(calls_log "$sb")" "issue edit 1311 --add-label" \
        "An unrecognised origin takes the gh default"
    assert_not_contains "$(calls_log "$sb")" "issue update" \
        "A recognised gitlab mirror does not override a non-empty origin"
    command rm -rf "$sb"
}

# No remotes at all: both reads come back empty and the gh default applies.
test_detect_no_remotes_defaults_to_gh() {
    local sb
    sb="$(new_sandbox)"
    make_remote_repo "$sb"
    run_lt_detect "$sb"
    assert_equals "0" "$RUN_RC" "The autodetected add exits 0"
    assert_contains "$(calls_log "$sb")" "issue edit 1311 --add-label" \
        "A repo with no remotes takes the gh default"
    command rm -rf "$sb"
}

# Outside any git repo: both git reads FAIL rather than print nothing, and the
# transition must still land on the gh default with exit 0 — a detector that
# returned non-zero here would abort the whole script under `set -e` at its
# `_lt_platform="$(lt_detect_platform)"` call site (mutation-checked). NOT
# pinned: the `|| true` guards inside the detector. errexit is off inside a
# command substitution without `inherit_errexit`, so removing them changes
# nothing observable. GIT_CEILING_DIRECTORIES stops discovery from climbing
# into an enclosing repo above the sandbox.
test_detect_outside_a_repo_defaults_to_gh() {
    local sb
    sb="$(new_sandbox)"
    command mkdir -p "$sb/norepo"
    plant_label_stub "$sb" gh status/pr-pending
    plant_label_stub "$sb" glab status/pr-pending
    RUN_OUT="$(cd "$sb/norepo" && command env -uBASH_ENV "${GIT_SCRUB[@]/#/-u}" \
        "${GIT_HERMETIC[@]}" "GIT_CEILING_DIRECTORIES=$sb" \
        "PATH=$sb/bin:$PATH" "$REAL_BASH" "$LT" set 1311 \
        --add status/pr-pending 2>&1)" && RUN_RC=0 || RUN_RC=$?
    assert_equals "0" "$RUN_RC" "Autodetect outside a repo still exits 0"
    assert_contains "$(calls_log "$sb")" "issue edit 1311 --add-label" \
        "Outside a repo, the gh default answers"
    command rm -rf "$sb"
}

# --- Dispatch ---------------------------------------------------------------

test_suite "label-transition.sh (#636/#921)"

run_test test_failed_add_does_not_remove "Failed add does NOT remove the existing label"
run_test test_failed_add_does_not_unlabel_gitlab "Failed glab add does NOT unlabel"
run_test test_successful_add_then_removes "Successful add is followed by the remove"
run_test test_add_precedes_remove "The add is issued before the remove"
run_test test_failed_remove_reports_stuck_label "Failed remove reports a stuck label (exit 3)"
run_test test_detect_prefers_origin_over_sorted_first_remote "Autodetect reads origin, not the first-sorted remote"
run_test test_detect_github_origin_with_gitlab_mirror "Autodetect: GitHub origin beats a gitlab mirror"
run_test test_detect_falls_back_to_first_remote_without_origin "Autodetect falls back to the first-sorted remote without origin"
run_test test_detect_unrecognised_origin_is_final "Autodetect: an unrecognised origin is still final"
run_test test_detect_no_remotes_defaults_to_gh "Autodetect: no remotes takes the gh default"
run_test test_detect_outside_a_repo_defaults_to_gh "Autodetect outside a git repo takes the gh default"
run_test test_absent_cli_exits_77 "Absent CLI exits the 77 sentinel"
run_test test_usage_errors_exit_2 "Usage errors exit 2"

generate_report
