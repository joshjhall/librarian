#!/usr/bin/env bash
# harness-stage.sh — the staged harness stays invisible to git (issue #1382).
#
# `harness-stage.sh stage` copies a harness to <cwd>/.claude/tmp/harness/. In
# librarian's own checkout the .gitignore `tmp/` rule hides it, which is exactly
# why the original gate never saw the bug: in a CONSUMER repo with no such rule,
# every golem worktree ended with `?? .claude/`, and worktree-rm.sh refused the
# teardown. So every case below builds a fresh consumer repo — never this one —
# and asserts the consequence that matters, `git status --porcelain` being
# empty, rather than only that an exclude line was written.
#
# Sibling of validate-harness-stage.sh, split out because that suite is near its
# size budget (plan-lens, #1382). Pure bash + git + coreutils. bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
STAGER="$REPO_ROOT/plugins/workflow/scripts/harness-stage.sh"

# The OUTER repo's GIT_DIR (a pre-push hook sets it) would pin every git call
# here — and the stager's — to librarian instead of the sandbox.
GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
unset "${GIT_SCRUB[@]}"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "harness-stage.sh keeps the stage git-ignored (#1382)"

SKIP_EXIT_CODE=77

if ! command -v git >/dev/null 2>&1; then
    skip_test "GATE DID NOT RUN — git not on PATH"
    generate_report
    exit "$SKIP_EXIT_CODE"
fi

# Physical path: macOS $TMPDIR is a symlink (/var -> /private/var) (#932).
FIXTURE="$(command mktemp -d)"
FIXTURE="$(cd "$FIXTURE" && command pwd -P)"
trap 'command chmod -R u+w "$FIXTURE" 2>/dev/null; command rm -rf "$FIXTURE"' EXIT

# Isolate from the operator's global/system git config (a global excludesFile
# covering .claude/ would make every case pass vacuously).
export HOME="$FIXTURE/home"
export GIT_CONFIG_NOSYSTEM=1
export XDG_CONFIG_HOME="$FIXTURE/home/.config"
# Stop git's repository discovery at the fixture: a TMPDIR that sits inside
# some checkout would otherwise make the "non-git" case run against THAT repo
# (and let the stager, which inherits this, write its exclude file).
export GIT_CEILING_DIRECTORIES="$FIXTURE"
command mkdir -p "$HOME"

# new_repo <name> — a consumer repo with one commit and NO ignore rules.
new_repo() {
    local r="$FIXTURE/$1"
    command mkdir -p "$r"
    git -C "${r:?}" init -q
    git -C "${r:?}" config user.email t@example.invalid
    git -C "${r:?}" config user.name t
    command printf 'x\n' >"$r/README"
    git -C "${r:?}" add README
    git -C "${r:?}" commit -q -m init
    command printf '%s' "$r"
}

LAST_OUT=""
LAST_ERR=""
LAST_RC=0
# run_stage <dir> — stage ship-issue into <dir>; stdout and stderr kept apart
# so a case can assert the warning went to stderr and the contract stayed clean.
run_stage() {
    local errf="$FIXTURE/stderr"
    LAST_OUT="$("$STAGER" stage ship-issue --dir "$1" 2>"$errf")" && LAST_RC=0 || LAST_RC=$?
    LAST_ERR="$(command cat "$errf")"
}

# porcelain <dir> — untracked files included; `|| true` keeps a git error from
# aborting the suite (it then shows up as a non-empty mismatch instead).
porcelain() { git -C "${1:?}" status --porcelain 2>&1 || true; }

count_rule() { command grep -c '^\*\*/\.claude/tmp/$' "$1" 2>/dev/null || true; }

# Precondition every case leans on: the harness really is unreachable from a
# sandbox repo, so `stage` copies (staged=true). Otherwise nothing is created
# and an empty porcelain proves nothing.
assert_staged() {
    assert_equals "0" "$LAST_RC" "stage exits 0"
    assert_contains "$LAST_OUT" "staged=true" "the harness was copied into the repo"
}

test_consumer_repo_status_stays_clean() {
    local r
    r="$(new_repo consumer)"
    local ci_rc=0
    git -C "${r:?}" check-ignore -q .claude/tmp/x || ci_rc=$?
    assert_equals "1" "$ci_rc" "control: the fresh repo does NOT ignore .claude/tmp (exit 1, not an error)"
    run_stage "$r"
    assert_staged
    assert_equals "" "$(porcelain "$r")" "git status --porcelain is empty after staging"
    assert_equals "1" "$(count_rule "$r/.git/info/exclude")" "info/exclude carries **/.claude/tmp/"
    assert_equals "" "$LAST_ERR" "no warning on the success path"
}

# The golem shape: the stage lands in a LINKED worktree, whose .git is a file.
# The rule must go to the common dir's info/exclude (shared by every worktree),
# and the worktree must then be clean enough for worktree-rm.sh's porcelain check.
test_linked_worktree_status_stays_clean() {
    local r wt
    r="$(new_repo main-checkout)"
    wt="$FIXTURE/wt-issue-1"
    git -C "${r:?}" worktree add -q -b feature/issue-1 "$wt"
    run_stage "$wt"
    assert_staged
    assert_equals "" "$(porcelain "$wt")" "the linked worktree's porcelain is empty"
    assert_equals "1" "$(count_rule "$r/.git/info/exclude")" \
        "the rule landed in the COMMON dir's info/exclude"
    assert_equals "" "$(porcelain "$r")" "the main checkout stays clean too"
}

test_restaging_adds_no_duplicate_rule() {
    local r
    r="$(new_repo idempotent)"
    run_stage "$r"
    run_stage "$r"
    assert_staged
    assert_equals "1" "$(count_rule "$r/.git/info/exclude")" "exactly one **/.claude/tmp/ line after two stages"
}

test_already_ignored_leaves_exclude_untouched() {
    local r before
    r="$(new_repo ignored)"
    command printf 'tmp/\n' >"$r/.gitignore"
    git -C "${r:?}" add .gitignore
    git -C "${r:?}" commit -q -m ignore
    before="$(command cat "$r/.git/info/exclude" 2>/dev/null || true)"
    run_stage "$r"
    assert_staged
    assert_equals "$before" "$(command cat "$r/.git/info/exclude" 2>/dev/null || true)" \
        "an already-ignored stage does not edit info/exclude"
    assert_equals "" "$(porcelain "$r")" "status is clean"
}

test_non_git_dir_is_a_quiet_noop() {
    local d="$FIXTURE/plain" in_repo=0
    command mkdir -p "$d"
    git -C "${d:?}" rev-parse --git-dir >/dev/null 2>&1 && in_repo=1
    assert_equals "0" "$in_repo" "precondition: the dir is NOT inside any git repository"
    run_stage "$d"
    assert_staged
    assert_equals "" "$LAST_ERR" "no git noise outside a repository"
}

test_unterminated_exclude_is_not_corrupted() {
    local r
    r="$(new_repo unterminated)"
    command printf '*.log' >"$r/.git/info/exclude"
    run_stage "$r"
    assert_staged
    assert_equals "1" "$(command grep -c '^\*\.log$' "$r/.git/info/exclude" || true)" \
        "the pre-existing last pattern survives intact"
    assert_equals "1" "$(count_rule "$r/.git/info/exclude")" "the new rule is on its own line"
    assert_equals "" "$(porcelain "$r")" "status is clean"
}

test_unwritable_exclude_warns_and_keeps_contract() {
    local r
    r="$(new_repo readonly)"
    command chmod a-w "$r/.git/info/exclude" "$r/.git/info"
    # Grouped so the redirect's own failure is absorbed (a trailing 2>/dev/null
    # applies after the >> fails and would still print).
    if { command printf 'x' >>"$r/.git/info/exclude"; } 2>/dev/null; then
        command chmod u+w "$r/.git/info/exclude" "$r/.git/info"
        skip_test "running as a user that ignores file modes (root?)"
        return 0
    fi
    run_stage "$r"
    command chmod u+w "$r/.git/info/exclude" "$r/.git/info"
    assert_staged
    assert_contains "$LAST_ERR" "info/exclude" "the warning names the exclude file"
    assert_contains "$LAST_ERR" "worktree-rm.sh will refuse" "the warning names the consequence"
    assert_not_contains "$LAST_OUT" "warning" "stdout keeps the three-key contract"
    assert_not_contains "$LAST_ERR" "Permission denied" "the raw shell diagnostic is absorbed"
}

# An inherited GIT_DIR must not redirect the stager to another repo's exclude.
test_inherited_git_dir_is_ignored() {
    local r other before
    r="$(new_repo subject)"
    other="$(new_repo bystander)"
    before="$(command cat "$other/.git/info/exclude")"
    LAST_OUT="$(GIT_DIR="$other/.git" "$STAGER" stage ship-issue --dir "$r" 2>/dev/null)" &&
        LAST_RC=0 || LAST_RC=$?
    assert_staged
    assert_equals "$before" "$(command cat "$other/.git/info/exclude")" \
        "the bystander repo's exclude is byte-for-byte untouched"
    assert_equals "" "$(porcelain "$r")" "the subject repo is clean"
}

# A stage rooted BELOW the work-tree top (`--dir` a subdirectory, or a session
# cwd inside the repo). An unanchored-looking `.claude/tmp/` is in fact anchored
# to the top by its interior slash and would miss this (review of #1382).
test_subdirectory_root_stays_clean() {
    local r
    r="$(new_repo subdir)"
    command mkdir -p "$r/pkg/app"
    run_stage "$r/pkg/app"
    assert_staged
    assert_equals "" "$(porcelain "$r")" "status is clean for a stage under a subdirectory"
    assert_equals "" "$LAST_ERR" "no warning: the rule matched at depth"
}

# Root-safe failure: `.git/info` as a regular FILE makes the write impossible
# for any uid (the chmod case above skips under root), while git itself still
# runs and reports the stage as not ignored.
test_impossible_exclude_write_warns_any_uid() {
    local r
    r="$(new_repo infofile)"
    command rm -rf "$r/.git/info"
    : >"$r/.git/info"
    run_stage "$r"
    assert_staged
    assert_contains "$LAST_ERR" "is not git-ignored" "the warning fires"
    assert_contains "$LAST_ERR" "worktree-rm.sh will refuse" "the warning names the consequence"
    assert_not_contains "$LAST_ERR" "Not a directory" "the raw mkdir/redirect diagnostic is absorbed"
    assert_not_contains "$LAST_OUT" "warning" "stdout keeps the three-key contract"
}

# A RELATIVE `--dir`. git runs with `-C <root>`, so a path still spelled
# relative to the caller's cwd is resolved twice (<root>/<root>/.claude/…). A
# ROOT-ANCHORED rule (`/.claude/tmp/`) is what tells the two apart: it covers
# the real stage but not the doubled path, so a doubled check misreads the stage
# as unignored and appends a redundant rule (review of #1382).
test_relative_dir_is_judged_at_the_real_path() {
    local r before
    r="$(new_repo relative)"
    command printf '/.claude/tmp/\n' >"$r/.gitignore"
    git -C "${r:?}" add .gitignore
    git -C "${r:?}" commit -q -m anchored
    before="$(command cat "$r/.git/info/exclude")"
    (cd "$FIXTURE" && run_stage relative &&
        command printf '%s\n' "$LAST_ERR" >"$FIXTURE/rel.err" &&
        command printf '%s\n%s\n' "$LAST_RC" "$LAST_OUT" >"$FIXTURE/rel.out")
    LAST_RC="$(command sed -n 1p "$FIXTURE/rel.out")"
    LAST_OUT="$(command sed -n '2,$p' "$FIXTURE/rel.out")"
    assert_staged
    assert_equals "" "$(command cat "$FIXTURE/rel.err")" "no spurious warning"
    assert_equals "$before" "$(command cat "$r/.git/info/exclude")" \
        "an anchored rule that covers the real stage is honored — no redundant append"
    assert_equals "" "$(porcelain "$r")" "status is clean"
}

# The same relative `--dir` with NO rule: pins the append path end to end
# (one rule, no warning, clean status). It does NOT discriminate the
# relativization of the post-write check — measured: `**/.claude/tmp/` also
# matches the doubled spelling, so that mutation survives here. The case above
# is the one that pins relativization.
test_relative_dir_append_is_verified() {
    local r
    r="$(new_repo relative-bare)"
    (cd "$FIXTURE" && run_stage relative-bare &&
        command printf '%s\n%s\n' "$LAST_RC" "$LAST_ERR" >"$FIXTURE/relb.out")
    assert_equals "0" "$(command sed -n 1p "$FIXTURE/relb.out")" "stage exits 0"
    assert_equals "" "$(command sed -n '2,$p' "$FIXTURE/relb.out")" "no warning after a successful append"
    assert_equals "1" "$(count_rule "$r/.git/info/exclude")" "exactly one rule appended"
    assert_equals "" "$(porcelain "$r")" "status is clean"
}

run_test test_consumer_repo_status_stays_clean "a consumer repo with no ignore rule stays clean"
run_test test_linked_worktree_status_stays_clean "a linked worktree (golem shape) stays clean"
run_test test_restaging_adds_no_duplicate_rule "re-staging adds no duplicate rule"
run_test test_already_ignored_leaves_exclude_untouched "an already-ignored stage leaves info/exclude alone"
run_test test_non_git_dir_is_a_quiet_noop "a non-git --dir stages quietly"
run_test test_unterminated_exclude_is_not_corrupted "an unterminated info/exclude is not corrupted"
run_test test_unwritable_exclude_warns_and_keeps_contract "an unwritable info/exclude warns, exit 0"
run_test test_inherited_git_dir_is_ignored "an inherited GIT_DIR cannot redirect the write"
run_test test_subdirectory_root_stays_clean "a stage rooted in a subdirectory stays clean"
run_test test_impossible_exclude_write_warns_any_uid "an impossible exclude write warns for any uid"
run_test test_relative_dir_is_judged_at_the_real_path "a relative --dir is judged at the real path"
run_test test_relative_dir_append_is_verified "a relative --dir append is verified without a false warning"

generate_report
