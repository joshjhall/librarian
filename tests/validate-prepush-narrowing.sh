#!/usr/bin/env bash
# Pre-push stage narrowing — tests/lib/narrow.sh (#1020).
#
# The narrowed hook runs only the stages a push's changed paths can affect. It
# is a TEXT-MATCH APPROXIMATION (it cannot follow indirect dependencies — see
# narrow.sh's header), so its safety rests entirely on the rules this gate pins:
#
#   - the MAPPING selects a stage by exact gate path, basename, split-suite
#     fragment dir, or owning skill directory;
#   - the ALWAYS-RUN set (lint-*, the repo-wide gates, any tree-walking gate)
#     runs whatever changed;
#   - every FAIL-OPEN path forces the full suite: shared plumbing, an empty or
#     unreadable list, and — the negative fixture that matters most — a path
#     that NO stage maps, alone or mixed in with mapped ones;
#   - the run is LOUD: a narrowed-out stage prints [NARROWED], a selected one
#     its reason, and the end banner says it was not a full pass and why.
#
# Most cases drive narrow_init over a fixture tree (fixture shards + gates) so
# each rule is isolated; a few run it over the REAL shard manifest to pin that
# the surveyed tree-walking gates really classify always-run there.
#
# Pure bash + coreutils; bash-3.2 clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
NARROW_LIB="$SCRIPT_DIR/lib/narrow.sh"
RUN_ALL="$SCRIPT_DIR/run-all.sh"
REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "pre-push stage narrowing (#1020)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/narrow-test.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# --- Fixture tree ------------------------------------------------------------
FX="$SANDBOX/repo"
command mkdir -p "$FX/tests/shards" "$FX/tests/gamma-frags"
fx_gate() { # fx_gate <name> <body>
    command printf '#!/usr/bin/env bash\n%s\n' "$2" >"$FX/tests/$1"
}
fx_gate lint-foo.sh '# a repo-wide linter'
fx_gate validate-walker.sh 'files="$(git ls-files)"'
fx_gate validate-alpha.sh 'S="$REPO_ROOT/plugins/p/scripts/alpha.sh"'
fx_gate validate-beta.sh 'S="$PLUGIN/beta.sh"'
fx_gate validate-gamma.sh 'source_fragments "$SCRIPT_DIR/gamma-frags" 10-x.sh'
command printf '# shellcheck shell=bash\nD="$REPO_ROOT/plugins/p/scripts/gamma-dep.sh"\n' \
    >"$FX/tests/gamma-frags/10-x.sh"
fx_gate validate-skilldir.sh 'SKILL_DIR="$REPO_ROOT/plugins/p/skills/thing"'
fx_gate validate-unrelated.sh '# names nothing'
# Names every shared-plumbing path, so each one is MAPPED — otherwise the
# unmapped-path rule would force the full suite on its own and shadow the
# plumbing rule the fail-open test is trying to pin.
fx_gate validate-plumbing.sh 'tests/lib/harness.sh tests/shards/10-a.sh tests/run-all.sh lefthook.yml bin/tool.sh .github/workflows/ci.yml'
command printf '%s\n' \
    'run_stage "Lint foo" bash "$SCRIPT_DIR/lint-foo.sh"' \
    'run_stage "Walker" bash "$SCRIPT_DIR/validate-walker.sh"' \
    'run_stage "Alpha" bash "$SCRIPT_DIR/validate-alpha.sh"' \
    'run_stage "Beta" bash "$SCRIPT_DIR/validate-beta.sh"' \
    'run_stage "Gamma" bash "$SCRIPT_DIR/validate-gamma.sh"' \
    'run_stage "Skill dir" bash "$SCRIPT_DIR/validate-skilldir.sh"' \
    'run_stage "Unrelated" bash "$SCRIPT_DIR/validate-unrelated.sh"' \
    'run_stage "Plumbing" bash "$SCRIPT_DIR/validate-plumbing.sh"' \
    >"$FX/tests/shards/10-a.sh"

# narrow_fx <changed path>... — run narrow_init over the fixture and print
#   ACTIVE=<0|1>, then the init output, then RUN:<label>\t<reason> and
#   SKIP:<label> rows.
narrow_fx() {
    local list="$SANDBOX/changed.txt"
    command printf '%s\n' "$@" >"$list"
    narrow_fx_list "$list"
}
narrow_fx_list() {
    NARROW_LIB_PATH="$NARROW_LIB" FX_ROOT="$FX" LIST="$1" "$REAL_BASH" -c '
        set -uo pipefail
        . "$NARROW_LIB_PATH"
        narrow_init "$LIST" "$FX_ROOT" "$FX_ROOT/tests" "$FX_ROOT/tests/shards" 10-a.sh
        printf "ACTIVE=%s\n" "${NARROW_ACTIVE:-0}"
        printf "%s" "$_NARROW_RUN" | while IFS= read -r l; do [ -n "$l" ] && printf "RUN:%s\n" "$l"; done
        printf "%s" "$_NARROW_SKIP" | while IFS= read -r l; do [ -n "$l" ] && printf "SKIP:%s\n" "$l"; done
    ' 2>&1
}

# --- The mapping -------------------------------------------------------------

test_exact_path_selects_its_gate() {
    local out
    out="$(narrow_fx plugins/p/scripts/alpha.sh)"
    assert_contains "$out" "ACTIVE=1" "a mapped path narrows"
    assert_contains "$out" "RUN:Alpha	covers: plugins/p/scripts/alpha.sh" \
        "the gate naming the path runs, with the path as its reason"
    assert_contains "$out" "SKIP:Beta" "a gate that names nothing changed is narrowed out"
    assert_contains "$out" "SKIP:Unrelated" "an unrelated gate is narrowed out"
}

test_overlapping_tokens_both_count() {
    # Two changed paths share a basename. The only gate naming either names
    # p's FULL path, which textually contains q's basename token. A `grep -o`
    # pattern-list pass reports only the leftmost-longest match, so q's token
    # was swallowed and q read as mapped by no stage (a spurious full run, and
    # a miscounted selection). Each token must be checked on its own.
    local out
    out="$(narrow_fx plugins/p/scripts/alpha.sh plugins/q/alpha.sh)"
    assert_contains "$out" "ACTIVE=1" "both paths are mapped, so the run narrows"
    assert_contains "$out" "RUN:Alpha	covers: plugins/p/scripts/alpha.sh (+1 more)" \
        "the gate is credited with covering BOTH paths"
}

test_basename_selects_its_gate() {
    assert_contains "$(narrow_fx plugins/q/beta.sh)" "RUN:Beta	covers: plugins/q/beta.sh" \
        "a gate naming only the basename is selected"
}

test_fragment_text_selects_its_entry_gate() {
    assert_contains "$(narrow_fx plugins/p/scripts/gamma-dep.sh)" "RUN:Gamma	covers:" \
        "a path named only in a split-suite FRAGMENT selects the entry gate"
}

test_fragment_file_selects_its_entry_gate() {
    assert_contains "$(narrow_fx tests/gamma-frags/10-x.sh)" "RUN:Gamma	covers: tests/gamma-frags/10-x.sh" \
        "editing a fragment selects the suite that sources it"
}

test_skill_dir_selects_its_gate() {
    assert_contains "$(narrow_fx plugins/p/skills/thing/templates/x.tmpl)" "RUN:Skill dir	covers:" \
        "a file under a skill directory a gate names selects that gate"
}

test_changed_gate_selects_itself() {
    assert_contains "$(narrow_fx tests/validate-unrelated.sh)" "RUN:Unrelated	covers: tests/validate-unrelated.sh" \
        "an edited gate runs itself"
}

# --- The always-run set ------------------------------------------------------

test_lint_gates_always_run() {
    assert_contains "$(narrow_fx plugins/p/scripts/alpha.sh)" "RUN:Lint foo	always-run: lint-* gate" \
        "a lint-* gate runs whatever changed"
}

test_tree_walking_gates_always_run() {
    assert_contains "$(narrow_fx plugins/p/scripts/alpha.sh)" "RUN:Walker	always-run: walks the tree" \
        "a gate that walks the tree runs whatever changed"
}

# --- Fail open to the full suite --------------------------------------------

assert_full() { # assert_full <output> <why-substring> <message>
    assert_contains "$1" "ACTIVE=0" "$3: narrowing is OFF"
    assert_contains "$1" "narrow: FULL SUITE — $2" "$3: the reason is printed"
    assert_not_contains "$1" "SKIP:" "$3: nothing is narrowed out"
}

test_unmapped_path_forces_full_suite() {
    # THE negative fixture: no gate names this path, its basename, or any
    # ancestor a gate names. Narrowing cannot justify skipping anything.
    assert_full "$(narrow_fx plugins/p/scripts/nobody-knows.sh)" \
        "plugins/p/scripts/nobody-knows.sh is mapped by no stage" "unmapped path"
}

test_unmapped_path_among_mapped_ones_forces_full_suite() {
    assert_full "$(narrow_fx plugins/p/scripts/alpha.sh plugins/p/scripts/nobody-knows.sh)" \
        "plugins/p/scripts/nobody-knows.sh is mapped by no stage" "one unmapped path among mapped ones"
}

# A push that DELETES a file lists that path (the wrapper diffs with
# --no-renames, pinned by test_deleted_file_is_listed in
# validate-prepush-quality-gates.sh). The mapping is textual and must stay so:
# an "absent from the tree, so ignore it" shortcut would turn a deletion nobody
# maps into a narrowed run — the same fail-closed-to-less shape as the cycle-4
# rename bug (#1294). Each case first proves the path really is absent, so the
# fixture cannot drift into a present-path test.
test_deleted_unmapped_path_forces_full_suite() {
    local p=plugins/p/scripts/retired-and-gone.sh
    assert_true "[ ! -e '$FX/$p' ]" "the deleted path is absent from the fixture tree"
    assert_full "$(narrow_fx "$p")" "$p is mapped by no stage" "deleted unmapped path"
    assert_full "$(narrow_fx plugins/p/scripts/alpha.sh "$p")" \
        "$p is mapped by no stage" "deleted unmapped path among mapped ones"
}

test_deleted_mapped_path_selects_its_gate() {
    # validate-alpha.sh names alpha.sh, which the fixture never creates: the
    # gate naming a deleted file is exactly the one the deletion can break.
    local p=plugins/p/scripts/alpha.sh out
    assert_true "[ ! -e '$FX/$p' ]" "the deleted path is absent from the fixture tree"
    out="$(narrow_fx "$p")"
    assert_contains "$out" "ACTIVE=1" "a deleted but mapped path narrows"
    assert_contains "$out" "RUN:Alpha	covers: $p" "the gate naming the deleted path runs"
    assert_contains "$out" "SKIP:Unrelated" "an unrelated gate is still narrowed out"
}

test_shared_plumbing_forces_full_suite() {
    # Each path is named by a fixture gate (validate-plumbing.sh), so it is
    # MAPPED: the full suite here can only come from the plumbing rule, and the
    # asserted reason is that rule's own wording, not the unmapped one.
    local p why
    while IFS='|' read -r p why; do
        assert_full "$(narrow_fx plugins/p/scripts/alpha.sh "$p")" "$p is $why" "fail-open path $p"
    done <<'ROWS'
tests/lib/harness.sh|shared test plumbing
tests/shards/10-a.sh|the shard manifest
tests/run-all.sh|the suite runner
lefthook.yml|the hook definition
bin/tool.sh|repo tooling
.github/workflows/ci.yml|CI/forge definitions
ROWS
}

# --- The hook's glob covers every named full-suite path (#1692) ---------------
# A path the pre-push glob misses never starts the hook, so its fail-open rule
# cannot apply. Both lists are READ from their own files; neither is restated.
# Out of scope: a path no stage maps, which also falls back to the full suite.

# failopen_samples <narrow.sh> — two sample paths (direct child, nested) per
# pattern in narrow_failopen_reason's case arms, plus UNPARSED (which no glob
# matches) when an arm was not understood.
failopen_samples() {
    command awk '
        /^narrow_failopen_reason\(\) \{/ { inf = 1; next }
        inf && /^\}/ { exit }
        inf { arms += gsub(/;;/, "&") }
        inf && /^        [^ #].*\)/ {
            parsed++
            sub(/\).*/, ""); gsub(/ /, "")
            n = split($0, pat, "|")
            for (i = 1; i <= n; i++) {
                a = b = pat[i]
                gsub(/\*/, "probe.sh", a); print a
                if (gsub(/\*/, "probe/deep.sh", b)) print b
            }
        }
        END { if (!arms || arms != parsed) print "UNPARSED" }' "$1"
}

# hook_globs <lefthook.yml> — the pre-push quality-gates glob, one per line.
# Nothing when the hook or the command also filters paths by a key not modelled
# here, so every path then reads as uncovered.
hook_globs() {
    command awk '
        /^[^ #]/ { inp = ($0 == "pre-push:"); inq = ing = 0 }
        inp && /^    [^ #]/ { inq = ($0 == "    quality-gates:"); ing = 0 }
        inp && /^  (exclude|files):/ { other = 1 }
        inq && /^      (exclude|files|file_types|root):/ { other = 1 }
        inq && /^      [^ #]/ { ing = ($0 == "      glob:"); next }
        ing && /^        - / { gsub(/^        - "|"$/, ""); out = out $0 "\n" }
        END { if (!other) printf "%s", out }' "$1"
}

# uncovered <narrow.sh> <lefthook.yml> — sample paths no hook glob matches, plus
# a plugins/ path: no fail-open arm names plugins/, but it must start the hook. In a
# `case` pattern `*` crosses `/`, as it does in lefthook's default matcher.
uncovered() {
    local p g hit globs
    globs="$(hook_globs "$2")"
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        hit=""
        while IFS= read -r g; do
            # shellcheck disable=SC2254  # g is a glob on purpose
            case "$p" in $g) hit=1 ;; esac
        done <<<"$globs"
        [ -n "$hit" ] || command printf '%s\n' "$p"
    done <<<"$(failopen_samples "$1")
plugins/probe/deep.sh"
}

test_hook_glob_covers_every_full_suite_path() {
    local hook="$REPO_ROOT/lefthook.yml" samples p
    samples="$(failopen_samples "$NARROW_LIB")"
    # Every sample must really be fail-open, or a misread list would pass.
    while IFS= read -r p; do
        assert_not_empty "$("$REAL_BASH" -c '. "$1"; narrow_failopen_reason "$2"' _ "$NARROW_LIB" "$p")" \
            "narrow.sh sends $p to the full suite"
    done <<<"$samples"
    assert_equals "" "$(uncovered "$NARROW_LIB" "$hook")" "the hook's glob matches every full-suite path"
}

test_hook_glob_drift_is_caught() {
    local hook="$REPO_ROOT/lefthook.yml" fx="$SANDBOX/lefthook-fx.yml" nfx="$SANDBOX/narrow-fx.sh" g
    # From the hook side: drop one entry at a time.
    for g in 'plugins/**' 'tests/**' 'bin/**' '.github/**' 'lefthook.yml'; do
        G="        - \"$g\"" command awk '$0 != ENVIRON["G"]' "$hook" >"$fx"
        assert_not_empty "$(uncovered "$NARROW_LIB" "$fx")" "a glob without $g is reported"
    done
    # The bug as filed: only the workflows directory, not all of .github.
    command sed 's|"\.github/\*\*"|".github/workflows/**"|' "$hook" >"$fx"
    assert_contains "$(uncovered "$NARROW_LIB" "$fx")" ".github/probe.sh" "a glob narrowed to workflows is reported"
    # Another hook's glob, right after quality-gates ends pre-push, is not ours.
    command printf '%s\n' 'pre-push:' '  commands:' '    quality-gates:' '      glob:' '        - "tests/**"' \
        'other:' '  commands:' '    x:' '      glob:' '        - "bin/**"' >"$fx"
    assert_equals "tests/**" "$(hook_globs "$fx")" "only the pre-push quality-gates glob is read"
    # A second path filter on the hook can undo a matching glob.
    for g in exclude files file_types root; do
        K="      $g:" command awk '{ print } $0 == "    quality-gates:" { print ENVIRON["K"] }' "$hook" >"$fx"
        assert_contains "$(uncovered "$NARROW_LIB" "$fx")" "bin/probe.sh" "a $g filter on the hook is reported"
    done
    # The same, one level up: a filter on the whole pre-push hook.
    for g in exclude files; do
        K="  $g:" command awk '{ print } $0 == "pre-push:" { print ENVIRON["K"] }' "$hook" >"$fx"
        assert_contains "$(uncovered "$NARROW_LIB" "$fx")" "bin/probe.sh" "a hook-level $g filter is reported"
    done
    # From narrow.sh's side: a new full-suite path the hook does not know.
    command awk '{ print } /^narrow_failopen_reason\(\)/ { f = 1 }
        f && /case "\$1" in/ { print "        newdir/* | new.toml) command printf new ;;"; f = 0 }' "$NARROW_LIB" >"$nfx"
    assert_equals "newdir/probe.sh
newdir/probe/deep.sh
new.toml" "$(uncovered "$nfx" "$hook")" "a new fail-open arm the glob misses is reported"
    # An arm the parser cannot read, or no function at all, is not "all covered".
    command sed 's/^        bin\/\*)/            bin\/*)/' "$NARROW_LIB" >"$nfx"
    assert_equals "UNPARSED" "$(uncovered "$nfx" "$hook")" "an unreadable arm is reported"
    command sed 's/^        bin\/\*).*;;/& newdir\/*) command printf new ;;/' "$NARROW_LIB" >"$nfx"
    assert_equals "UNPARSED" "$(uncovered "$nfx" "$hook")" "a second arm on one line is reported"
    : >"$nfx"
    assert_equals "UNPARSED" "$(uncovered "$nfx" "$hook")" "a missing function is reported"
}

test_empty_list_forces_full_suite() {
    : >"$SANDBOX/empty.txt"
    assert_full "$(narrow_fx_list "$SANDBOX/empty.txt")" "empty change list" "empty list"
}

test_unreadable_list_forces_full_suite() {
    assert_full "$(narrow_fx_list "$SANDBOX/does-not-exist.txt")" "changed-file list unreadable" "missing list"
}

# --- Loud reporting, through the REAL run_stage / print_summary --------------

# mini_run <narrow-active 0|1> — the real run_stage (sliced from run-all.sh)
# over two stages, one of which is in the skip table.
mini_run() {
    RUN_ALL_PATH="$RUN_ALL" NARROW_LIB_PATH="$NARROW_LIB" ACT="$1" MARK="$SANDBOX/ran" \
        GITHUB_STEP_SUMMARY="${MINI_SUMMARY:-}" "$REAL_BASH" -c '
        set -uo pipefail
        rc=0
        failed_stages=""
        SKIP_EXIT_CODE=77
        . "$NARROW_LIB_PATH"
        eval "$(command sed -n "/^run_stage() {/,/^}/p" "$RUN_ALL_PATH")"
        eval "$(command sed -n "/^print_summary() {/,/^}/p" "$RUN_ALL_PATH")"
        command rm -f "$MARK"
        if [ "$ACT" = 1 ]; then
            NARROW_ACTIVE=1
            _NARROW_SKIP="Skipped stage
"
            _NARROW_RUN="Kept stage	covers: x.sh
"
        fi
        run_stage "Skipped stage" touch "$MARK"
        run_stage "Kept stage" true
        narrow_banner
        print_summary
        [ -e "$MARK" ] && echo "MARK-EXISTS" || echo "MARK-ABSENT"
    ' 2>&1
}

test_narrowed_stage_does_not_run_and_says_so() {
    local out
    out="$(mini_run 1)"
    assert_contains "$out" "[NARROWED] Skipped stage — no changed path maps to it (not run)" \
        "a narrowed-out stage is named"
    assert_contains "$out" "MARK-ABSENT" "a narrowed-out stage's command did not execute"
    assert_contains "$out" "[narrow] Kept stage — runs (covers: x.sh)" \
        "a selected stage prints why it runs"
}

test_narrowed_banner_carries_the_caveat() {
    local out
    out="$(mini_run 1)"
    assert_contains "$out" "NARROWED RUN — 1 stage(s) ran, 1 narrowed out" "the banner counts both sides"
    assert_contains "$out" "This is NOT a full pass" "the banner says it is not a full pass"
    assert_contains "$out" "text-match" "the banner names the approximation"
    assert_contains "$out" "cannot follow indirect dependencies" "the banner names its blind spot"
    assert_contains "$out" "LIBRARIAN_PREPUSH_FULL=1" "the banner names the escape hatch"
    assert_contains "$out" "All SELECTED test stages passed (NARROWED RUN" \
        "the verdict line does not claim a full pass"
    assert_not_contains "$out" "All test stages passed" "the full-pass line is not printed"
}

# --- The GitHub job summary (#1329) -----------------------------------------
# A narrowed CI run must say NARROWED where a reviewer looks. Driven through the
# REAL run_stage, so a summary writer that is defined but never called fails.

test_narrowed_run_writes_the_job_summary() {
    local sum="$SANDBOX/summary-narrowed.md" body
    : >"$sum"
    MINI_SUMMARY="$sum" mini_run 1 >/dev/null
    body="$(command cat "$sum")"
    assert_contains "$body" "### NARROWED — not a full pass" "the summary carries the NARROWED heading"
    assert_contains "$body" "- Skipped stage" "the summary lists the narrowed-out stage"
    assert_not_contains "$body" "- Kept stage" "a stage that ran is not listed as skipped"
    assert_contains "$body" "1 stage(s) ran, 1 narrowed out" "the summary closes with both counts"
}

test_full_run_writes_no_narrowed_summary() {
    local sum="$SANDBOX/summary-full.md"
    : >"$sum"
    MINI_SUMMARY="$sum" mini_run 0 >/dev/null
    assert_equals "" "$(command cat "$sum")" "an un-narrowed run writes nothing NARROWED to the summary"
}

test_summary_is_a_noop_off_ci() {
    local out
    out="$(MINI_SUMMARY="" mini_run 1)"
    assert_contains "$out" "[NARROWED] Skipped stage" "off CI the log still names the stage"
    assert_not_contains "$out" "GITHUB_STEP_SUMMARY" "no unbound-variable noise when the summary is unset"
}

test_unwritable_summary_never_fails_the_run() {
    local out
    out="$(MINI_SUMMARY="$SANDBOX/no-such-dir/summary.md" mini_run 1)"
    assert_contains "$out" "[narrow] Kept stage — runs" "the run continues past an unwritable summary"
    assert_contains "$out" "All SELECTED test stages passed" "an unwritable summary does not fail the run"
}

test_unnarrowed_run_is_unchanged() {
    local out
    out="$(mini_run 0)"
    assert_contains "$out" "MARK-EXISTS" "without narrowing every stage runs"
    assert_not_contains "$out" "NARROWED" "without narrowing nothing claims to be narrowed"
    assert_contains "$out" "All test stages passed" "the ordinary verdict is unchanged"
}

# --- The real shard manifest -------------------------------------------------

# narrow_real <changed path>... — narrow_init over the REAL tree.
narrow_real() {
    local list="$SANDBOX/real.txt"
    command printf '%s\n' "$@" >"$list"
    NARROW_LIB_PATH="$NARROW_LIB" ROOT="$REPO_ROOT" LIST="$list" "$REAL_BASH" -c '
        set -uo pipefail
        . "$NARROW_LIB_PATH"
        shards="$(command sed -n "s/^SHARDS=\"\(.*\)\"$/\1/p" "$ROOT/tests/run-all.sh")"
        # shellcheck disable=SC2086
        narrow_init "$LIST" "$ROOT" "$ROOT/tests" "$ROOT/tests/shards" $shards
        printf "ACTIVE=%s\n" "${NARROW_ACTIVE:-0}"
        printf "%s" "$_NARROW_RUN" | while IFS= read -r l; do [ -n "$l" ] && printf "RUN:%s\n" "$l"; done
        printf "%s" "$_NARROW_SKIP" | while IFS= read -r l; do [ -n "$l" ] && printf "SKIP:%s\n" "$l"; done
    ' 2>&1
}

REAL_OUT=""
real_out() {
    [ -n "$REAL_OUT" ] || REAL_OUT="$(narrow_real plugins/workflow/scripts/context-budget.sh)"
    command printf '%s' "$REAL_OUT"
}

label_of() { # the run_stage label dispatching tests/<gate>
    command sed -n "s|^[[:space:]]*run_stage \"\([^\"]*\)\" [a-z]* \"\$SCRIPT_DIR/$1\".*|\1|p" \
        "$SCRIPT_DIR"/shards/*.sh | command head -n1
}

test_real_tree_narrows_a_one_script_push() {
    local out
    out="$(real_out)"
    assert_contains "$out" "ACTIVE=1" "a one-script push narrows on the real tree"
    assert_contains "$out" "RUN:$(label_of validate-context-budget.sh)	covers: plugins/workflow/scripts/context-budget.sh" \
        "the script's own suite is selected"
    assert_contains "$out" "SKIP:" "and something is actually narrowed out (non-vacuity)"
}

test_real_walkers_always_run() {
    # The tree-walking gates found by the #1020 survey: each covers files it
    # never names, so each must classify always-run on the real tree. A gate
    # renamed away leaves an empty label — reported, not silently skipped.
    local g label out
    out="$(real_out)"
    for g in validate-contracts.sh validate-prescans.sh validate-prescan-differential.sh \
        validate-scanner-category-parity.sh validate-python-ports.sh validate-prelude-sync.sh \
        validate-label-lifecycle.sh validate-next-issue-handoff.sh validate-review-authority.sh \
        validate-bash-guard.sh validate-okf-authoring.sh validate-okf-bundle.sh \
        validate-golem-tree-invariants.sh; do
        label="$(label_of "$g")"
        assert_not_empty "$label" "$g is still dispatched by a shard"
        [ -n "$label" ] || continue
        assert_contains "$out" "RUN:$label	always-run:" "$g ($label) always runs"
    done
}

test_real_golem_suite_is_path_mapped() {
    # #1330: the golem helper suite was always-run only because one fragment
    # walked plugins/. That scan moved to validate-golem-tree-invariants.sh
    # (always-run, above); the suite itself must now map by path, or every push
    # pays its 4-8 minutes again. A new tree scan added to a fragment fails here.
    local out label
    label="$(label_of validate-golem-scripts.sh)"
    assert_not_empty "$label" "validate-golem-scripts.sh is still dispatched by a shard"
    out="$(narrow_real plugins/workflow/scripts/golem-launch.sh)"
    assert_contains "$out" "RUN:$label	covers: plugins/workflow/scripts/golem-launch.sh" \
        "a golem-launch.sh push selects the golem suite by path, not as always-run"
    out="$(real_out)"
    assert_not_contains "$out" "RUN:$label	always-run:" \
        "the golem suite is no longer classified always-run"
}

test_real_repo_wide_gates_always_run() {
    local out
    out="$(real_out)"
    assert_contains "$out" "RUN:Manifest validation	always-run:" "manifest validation always runs"
    assert_contains "$out" "RUN:$(label_of lint-skills-agents.sh)	always-run:" \
        "the file-mode / exec-bit gate always runs"
    assert_contains "$out" "RUN:$(label_of lint-shell-portability.sh)	always-run:" \
        "shell portability always runs"
}

test_real_template_maps_through_its_skill_dir() {
    # validate-repo-baseline-templates.sh walks `find "$TEMPLATES"` — a variable
    # the walk idiom cannot see — so it is NOT always-run; the skill-dir token is
    # what must select it for a template edit.
    assert_contains "$(narrow_real plugins/dev-core/skills/repo-baseline/templates/core/README.md.tmpl)" \
        "RUN:$(label_of validate-repo-baseline-templates.sh)	covers:" \
        "a template edit selects the templates gate"
}

# --- The per-file lint scope -------------------------------------------------

test_lint_scope_filters_to_changed_scripts() {
    local corpus out
    corpus="$REPO_ROOT/a.sh
$REPO_ROOT/tests/b.sh
$REPO_ROOT/c.sh"
    command printf 'tests/b.sh\nplugins/x.md\n' >"$SANDBOX/scope.txt"
    out="$(PREPUSH_CHANGED_FILES="$SANDBOX/scope.txt" "$REAL_BASH" -c \
        '. "$1"; narrow_scope_scripts "$2" "$3"' _ "$NARROW_LIB" "$REPO_ROOT" "$corpus")"
    assert_equals "$REPO_ROOT/tests/b.sh" "$out" "only the changed script is scanned"
}

test_lint_scope_is_a_noop_without_the_list() {
    local corpus="$REPO_ROOT/a.sh
$REPO_ROOT/c.sh" out
    out="$(env -uPREPUSH_CHANGED_FILES "$REAL_BASH" -c \
        '. "$1"; narrow_scope_scripts "$2" "$3"' _ "$NARROW_LIB" "$REPO_ROOT" "$corpus")"
    assert_equals "$corpus" "$out" "without PREPUSH_CHANGED_FILES the full corpus is scanned"
    out="$(PREPUSH_CHANGED_FILES="$SANDBOX/nope.txt" "$REAL_BASH" -c \
        '. "$1"; narrow_scope_scripts "$2" "$3"' _ "$NARROW_LIB" "$REPO_ROOT" "$corpus")"
    assert_equals "$corpus" "$out" "an unreadable list scans MORE (the full corpus), never less"
}

test_lint_scope_note_is_loud() {
    local out
    out="$(PREPUSH_CHANGED_FILES=x "$REAL_BASH" -c '. "$1"; narrow_scope_note "a
b
c" "b"' _ "$NARROW_LIB")"
    assert_contains "$out" "NARROWED: scoped to 1 changed script(s) of 3" "a scoped lint says so"
}

test_both_lints_are_wired_to_the_scope() {
    local f
    # lint-shellcheck scopes through narrow_scope_scripts; lint-shell-portability
    # scopes through the test tier (#1331): smoke = changed scripts + canaries.
    assert_true "command grep -q '^scan_list=\"\$(narrow_scope_scripts ' '$SCRIPT_DIR/lint-shellcheck.sh'" \
        "lint-shellcheck.sh builds its scan list through narrow_scope_scripts"
    assert_true "command grep -qE '^tier_smoke_corpus ' '$SCRIPT_DIR/lint-shell-portability.sh'" \
        "lint-shell-portability.sh builds its smoke scan list through tier_smoke_corpus"
    for f in lint-shell-portability.sh lint-shellcheck.sh; do
        assert_true "command grep -q '^done <<<\"\$scan_list\"' '$SCRIPT_DIR/$f'" \
            "$f iterates the SCOPED list"
    done
}

test_path_mapped_only_in_a_sibling_shard_still_narrows() {
    # A --parallel child runs ONE shard but must judge "mapped by any stage?"
    # against the WHOLE manifest. Fixture: shard B maps the path, shard A does
    # not. Enumerating only A would call it unmapped and run A in full.
    local fx2="$SANDBOX/two" out
    command mkdir -p "$fx2/tests/shards"
    command printf '#!/usr/bin/env bash\n# names nothing\n' >"$fx2/tests/validate-a.sh"
    command printf '#!/usr/bin/env bash\nS=plugins/p/only-b.sh\n' >"$fx2/tests/validate-b.sh"
    command printf 'run_stage "A" bash "$SCRIPT_DIR/validate-a.sh"\n' >"$fx2/tests/shards/10-a.sh"
    command printf 'run_stage "B" bash "$SCRIPT_DIR/validate-b.sh"\n' >"$fx2/tests/shards/20-b.sh"
    command printf 'plugins/p/only-b.sh\n' >"$SANDBOX/only-b.txt"
    out="$(NARROW_LIB_PATH="$NARROW_LIB" R="$fx2" L="$SANDBOX/only-b.txt" "$REAL_BASH" -c '
        . "$NARROW_LIB_PATH"
        narrow_init "$L" "$R" "$R/tests" "$R/tests/shards" 10-a.sh 20-b.sh >/dev/null
        printf "ACTIVE=%s SKIP=%s" "${NARROW_ACTIVE:-0}" "$(printf "%s" "$_NARROW_SKIP" | tr "\n" ,)"
    ')"
    assert_equals "ACTIVE=1 SKIP=A," "$out" \
        "over the whole manifest, a path mapped only in shard B narrows (A is skipped)"
    # And run-all.sh must actually hand narrow_init the whole manifest, never
    # just this invocation's --shard selection.
    assert_true "command grep -qE '^[[:space:]]+\"\\\$SCRIPT_DIR/shards\" \\\$SHARDS\$' '$RUN_ALL'" \
        "run-all.sh passes \$SHARDS (the whole manifest) to narrow_init"
}

test_ambient_scope_is_cleared_before_narrowing() {
    # A PREPUSH_CHANGED_FILES inherited from the environment must never scope a
    # full run's lints: run-all.sh clears it before narrow_init can set it.
    local unset_line init_line
    unset_line="$(command grep -n '^unset PREPUSH_CHANGED_FILES$' "$RUN_ALL" | command cut -d: -f1)"
    init_line="$(command grep -n '^    narrow_init ' "$RUN_ALL" | command cut -d: -f1)"
    assert_not_empty "$unset_line" "run-all.sh clears an inherited PREPUSH_CHANGED_FILES"
    assert_not_empty "$init_line" "run-all.sh calls narrow_init (non-vacuity)"
    assert_true "[ -n '$unset_line' ] && [ -n '$init_line' ] && [ '$unset_line' -lt '$init_line' ]" \
        "the clear happens before narrowing decides"
}

# build_ambient_tree <dir> <run-all source> — a runnable copy of the suite entry
# point over fixture shards (#1297). lib/ is the REAL tests/lib, so narrow.sh,
# shards.sh and hermetic-env.sh are the code under test; only the stages are
# fake. SHARDS is hard-coded in run-all.sh, so every listed file must exist
# (source_shards fails on a listed-but-missing one) — the empty ones are derived
# from that manifest so a new shard cannot break this fixture — and the partition gate is
# stubbed because the real one validates the real tree, not this fixture.
build_ambient_tree() {
    local t="$1/tests" s
    command mkdir -p "$t/shards"
    command cp "$2" "$t/run-all.sh"
    for s in $(command sed -n 's/^SHARDS="\([^"]*\)".*/\1/p' "$2"); do
        command printf '# shellcheck shell=bash\n' >"$t/shards/$s"
    done
    command ln -s "$SCRIPT_DIR/lib" "$t/lib"
    command printf '#!/usr/bin/env bash\nexit 0\n' >"$t/validate-shards.sh"
    command printf '# shellcheck shell=bash\nrun_stage "Stub scoped lint" bash "$SCRIPT_DIR/lint-stub.sh"\n' \
        >"$t/shards/10-portability.sh"
    # Scopes itself exactly as lint-shellcheck.sh does, through the REAL helpers,
    # so the note asserted below is the one a real per-file lint would print.
    cat >"$t/lint-stub.sh" <<'STUB_EOF'
#!/usr/bin/env bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
. "$SCRIPT_DIR/lib/narrow.sh"
corpus="$REPO_ROOT/tests/lint-stub.sh"
scan="$(narrow_scope_scripts "$REPO_ROOT" "$corpus")"
narrow_scope_note "$corpus" "$scan"
echo "STUB-LINT-RAN"
STUB_EOF
}

test_ambient_scope_cannot_narrow_a_full_run() {
    # Behavioural twin of the layout check above (#1297): a FULL run (no
    # --changed-files) with a stale PREPUSH_CHANGED_FILES exported must not scope
    # its per-file lints. The mutant (the unset line deleted) is the in-test
    # mutation control: it proves the stub really reads the variable, so the
    # real copy's silence is the unset's doing and not a vacuous pass.
    local real="$SANDBOX/ambient-real" mutant="$SANDBOX/ambient-mutant" list out rc
    build_ambient_tree "$real" "$RUN_ALL"
    command sed -e '/^unset PREPUSH_CHANGED_FILES$/d' "$RUN_ALL" >"$SANDBOX/run-all.mutant"
    assert_equals "0" "$(command grep -c '^unset PREPUSH_CHANGED_FILES$' "$SANDBOX/run-all.mutant" || true)" \
        "the mutant really lacks the unset line (non-vacuity)"
    build_ambient_tree "$mutant" "$SANDBOX/run-all.mutant"
    list="$SANDBOX/ambient-list.txt"
    command printf 'tests/lint-stub.sh\n' >"$list"

    rc=0
    out="$(PREPUSH_CHANGED_FILES="$list" "$REAL_BASH" "$real/tests/run-all.sh" --shard 10 2>&1)" || rc=$?
    assert_equals "0" "$rc" "the fixture full run passes"
    assert_contains "$out" "STUB-LINT-RAN" "the stub lint ran (non-vacuity)"
    assert_not_contains "$out" "NARROWED: scoped to" \
        "an inherited PREPUSH_CHANGED_FILES does not scope a full run's lint"

    out="$(PREPUSH_CHANGED_FILES="$list" "$REAL_BASH" "$mutant/tests/run-all.sh" --shard 10 2>&1)" || true
    assert_contains "$out" "NARROWED: scoped to 1 changed script(s) of 1" \
        "mutation control: without the unset, the inherited value scopes the lint"
}

test_real_lints_scan_only_the_listed_script() {
    # End to end through the REAL per-file lints: scoped to one script, each
    # inspects that script, says so, and still passes. ~2s each. Neither
    # inspects run-all.sh; the portability smoke tier also scans its fixed
    # canaries (#1331), so "no other script" is not asserted for it.
    local f out rc
    command printf 'tests/lib/narrow.sh\n' >"$SANDBOX/one.txt"
    for f in lint-shell-portability.sh lint-shellcheck.sh; do
        rc=0
        out="$(PREPUSH_CHANGED_FILES="$SANDBOX/one.txt" "$REAL_BASH" "$SCRIPT_DIR/$f" 2>&1)" || rc=$?
        # 77: the linter binary is absent on this host, so that gate skips.
        [ "$rc" -ne 77 ] || continue
        assert_equals "0" "$rc" "$f passes when scoped to one clean script"
        case "$f" in
            lint-shell-portability.sh)
                assert_contains "$out" "[SMOKE] Shell portability:" "$f reports its smoke scope (#1331)"
                ;;
            *) assert_contains "$out" "NARROWED: scoped to 1 changed script(s) of" "$f reports its scope" ;;
        esac
        assert_contains "$out" "tests/lib/narrow.sh:" "$f inspects the listed script"
        assert_not_contains "$out" "tests/run-all.sh:" "$f inspects no unlisted script"
    done
}

run_test test_exact_path_selects_its_gate "mapping: the gate naming the exact path is selected"
run_test test_basename_selects_its_gate "mapping: a gate naming the basename is selected"
run_test test_overlapping_tokens_both_count "mapping: a token inside a longer matched token still counts"
run_test test_fragment_text_selects_its_entry_gate "mapping: a path named in a fragment selects the entry gate"
run_test test_fragment_file_selects_its_entry_gate "mapping: an edited fragment selects its suite"
run_test test_skill_dir_selects_its_gate "mapping: a file under a named skill dir selects the gate"
run_test test_changed_gate_selects_itself "mapping: an edited gate selects itself"
run_test test_lint_gates_always_run "always-run: lint-* gates"
run_test test_tree_walking_gates_always_run "always-run: tree-walking gates"
run_test test_unmapped_path_forces_full_suite "fail-open: an UNMAPPED path forces the full suite (negative fixture)"
run_test test_unmapped_path_among_mapped_ones_forces_full_suite "fail-open: one unmapped path among mapped ones forces the full suite"
run_test test_deleted_unmapped_path_forces_full_suite "fail-open: a DELETED path no stage maps forces the full suite, naming it"
run_test test_deleted_mapped_path_selects_its_gate "mapping: a deleted path a gate still names selects that gate"
run_test test_shared_plumbing_forces_full_suite "fail-open: tests/lib, tests/shards, run-all.sh, lefthook.yml, bin/, .github/ force the full suite"
run_test test_hook_glob_covers_every_full_suite_path "the pre-push glob matches every path narrow_failopen_reason names (#1692)"
run_test test_hook_glob_drift_is_caught "glob drift is reported from either side (#1692)"
run_test test_empty_list_forces_full_suite "fail-open: an empty change list forces the full suite"
run_test test_unreadable_list_forces_full_suite "fail-open: an unreadable change list forces the full suite"
run_test test_narrowed_stage_does_not_run_and_says_so "loud: a narrowed stage is named and not executed"
run_test test_narrowed_banner_carries_the_caveat "loud: the banner says NOT a full pass, and why"
run_test test_narrowed_run_writes_the_job_summary "summary: a narrowed run writes NARROWED + the skipped stages (#1329)"
run_test test_full_run_writes_no_narrowed_summary "summary: an un-narrowed run writes nothing NARROWED"
run_test test_summary_is_a_noop_off_ci "summary: a no-op when GITHUB_STEP_SUMMARY is unset"
run_test test_unwritable_summary_never_fails_the_run "summary: an unwritable summary never fails the run"
run_test test_unnarrowed_run_is_unchanged "an un-narrowed run is byte-for-byte the old behaviour"
run_test test_real_tree_narrows_a_one_script_push "real tree: a one-script push narrows and selects its suite"
run_test test_real_walkers_always_run "real tree: every surveyed tree-walking gate always runs"
run_test test_real_golem_suite_is_path_mapped "real tree: the golem helper suite maps by path, not always-run (#1330)"
run_test test_real_repo_wide_gates_always_run "real tree: manifest, exec-bit and portability gates always run"
run_test test_real_template_maps_through_its_skill_dir "real tree: a template edit maps through its skill dir"
run_test test_lint_scope_filters_to_changed_scripts "lint scope: only changed scripts are scanned"
run_test test_lint_scope_is_a_noop_without_the_list "lint scope: unset or unreadable list scans the full corpus"
run_test test_lint_scope_note_is_loud "lint scope: a scoped lint says so"
run_test test_both_lints_are_wired_to_the_scope "lint scope: both per-file lints use it"
run_test test_real_lints_scan_only_the_listed_script "lint scope: the real lints scan only the listed script"
run_test test_path_mapped_only_in_a_sibling_shard_still_narrows "a path mapped only in a sibling shard narrows (whole-manifest enumeration)"
run_test test_ambient_scope_is_cleared_before_narrowing "an inherited PREPUSH_CHANGED_FILES is cleared before narrowing"
run_test test_ambient_scope_cannot_narrow_a_full_run "behaviour: an inherited PREPUSH_CHANGED_FILES cannot scope a full run (#1297)"

generate_report
