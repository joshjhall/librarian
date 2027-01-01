#!/usr/bin/env bash
# review-audit's own harness-stage.sh (issue #1405).
#
# codebase-audit used to reach into the `workflow` plugin for the stager and,
# with `workflow` not installed, fell back to prose: "copy workflow.js by hand".
# That copy got no git exclude rule (#1382), so a consumer repo kept an untracked
# `.claude/`. review-audit now ships the stager itself. Two things can break that:
#
#   - the copies drift, so a fix (e.g. #1401's narrower rule) reaches only one;
#   - the copy stops resolving its own plugin's harness when it is ALONE.
#
# The stager's behaviour in general is covered by validate-harness-stage.sh and
# validate-harness-stage-exclude.sh, and byte-identity extends that to the copy.
#
# Pure bash + git + coreutils. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WORKFLOW_COPY="$REPO_ROOT/plugins/workflow/scripts/harness-stage.sh"
AUDIT_COPY="$REPO_ROOT/plugins/review-audit/scripts/harness-stage.sh"
AUDIT_SKILL="$REPO_ROOT/plugins/review-audit/skills/codebase-audit"

# The OUTER repo's GIT_DIR (a pre-push hook sets it) would pin every git call
# here to librarian instead of the sandbox. An inherited harness override would
# bypass the resolution under test.
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR \
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    LIBRARIAN_HARNESS_CODEBASE_AUDIT LIBRARIAN_HARNESS_SHIP_ISSUE

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "review-audit ships its own harness stager (#1405)"

SKIP_EXIT_CODE=77

if ! command -v git >/dev/null 2>&1; then
    skip_test "GATE DID NOT RUN — git not on PATH"
    generate_report
    exit "$SKIP_EXIT_CODE"
fi

# Physical path: macOS $TMPDIR is a symlink (/var -> /private/var) (#932).
FIXTURE="$(command mktemp -d)"
FIXTURE="$(cd "$FIXTURE" && command pwd -P)"
trap 'command rm -rf "$FIXTURE"' EXIT

# Isolate from the operator's git config: a global excludesFile covering
# .claude/ would make the clean-status case pass vacuously.
export HOME="$FIXTURE/home"
export GIT_CONFIG_NOSYSTEM=1
export XDG_CONFIG_HOME="$FIXTURE/home/.config"
export GIT_CEILING_DIRECTORIES="$FIXTURE"
command mkdir -p "$HOME"

# install_alone <plugin-root> — review-audit's stager and harness, and no
# `workflow` plugin anywhere beside it.
install_alone() {
    command mkdir -p "$1/scripts" "$1/skills/codebase-audit"
    command cp -p "$AUDIT_COPY" "$1/scripts/harness-stage.sh"
    command cp "$AUDIT_SKILL/workflow.js" "$1/skills/codebase-audit/workflow.js"
}

# assert_alone_stage_is_clean <stager> <repo-name> — run the stager from inside
# a fresh consumer repo, as the skill does, and check what it leaves behind.
assert_alone_stage_is_clean() {
    local stager="$1" repo="$FIXTURE/$2" out rc=0 ignored=0
    git init -q "$repo"
    git -C "${repo:?}" check-ignore -q .claude/tmp/x || ignored=$?
    assert_equals "1" "$ignored" "control: the fresh repo does not ignore .claude/tmp"

    out="$(cd "$repo" && "$stager" stage codebase-audit 2>&1)" || rc=$?
    assert_equals "0" "$rc" "stage exits 0 with workflow absent"
    assert_contains "$out" "staged=true" "the harness was copied into the repo"
    assert_not_contains "$out" "warning" "no warning on the success path"
    assert_true "command cmp -s '$AUDIT_SKILL/workflow.js' '$repo/.claude/tmp/harness/codebase-audit.workflow.js'" \
        "the staged file is codebase-audit's harness"
    assert_equals "" "$(git -C "${repo:?}" status --porcelain 2>&1)" \
        "git status --porcelain is empty after staging"
}

test_copies_are_identical() {
    assert_file_exists "$WORKFLOW_COPY" "the workflow copy exists"
    assert_file_exists "$AUDIT_COPY" "the review-audit copy exists"
    assert_true "[ -s '$WORKFLOW_COPY' ]" "the compared file is not empty"
    assert_true "[ -x '$AUDIT_COPY' ]" "the review-audit copy is executable"
    assert_true "command cmp -s '$WORKFLOW_COPY' '$AUDIT_COPY'" \
        "the copies are byte-identical (edit one, then cp it over the other)"
}

test_installed_layout_alone() {
    local root="$FIXTURE/cache/review-audit/1.2.3"
    install_alone "$root"
    assert_alone_stage_is_clean "$root/scripts/harness-stage.sh" consumer-installed
}

test_dev_layout_alone() {
    local root="$FIXTURE/plugins/review-audit"
    install_alone "$root"
    assert_alone_stage_is_clean "$root/scripts/harness-stage.sh" consumer-dev
}

# The skill must call the copy in its own plugin. A reach into `workflow`, or a
# return of the hand-copy fallback, restores the defect with both copies green.
test_skill_calls_its_own_copy() {
    local body
    body="$(command cat "$AUDIT_SKILL/SKILL.md")"
    # shellcheck disable=SC2016 # the literal, unexpanded recipe text
    assert_contains "$body" '${CLAUDE_PLUGIN_ROOT}/scripts/harness-stage.sh stage codebase-audit' \
        "SKILL.md stages through its own plugin's script"
    assert_not_contains "$body" 'workflow/scripts/harness-stage.sh' \
        "SKILL.md does not reach into the workflow plugin for the stager"
    assert_not_contains "$body" '.claude/tmp/harness' \
        "SKILL.md does not describe a hand-made copy"
}

run_test test_copies_are_identical "the two harness-stage.sh copies are identical"
run_test test_installed_layout_alone "installed layout, workflow absent: consumer repo stays clean"
run_test test_dev_layout_alone "flat layout, workflow absent: consumer repo stays clean"
run_test test_skill_calls_its_own_copy "codebase-audit calls its own plugin's stager"

generate_report
