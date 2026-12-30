#!/usr/bin/env bash
# Test tiers: smoke vs full, and the weekly regression tier (issue #1331).
#
# THREE THINGS UNDER TEST, each of which fails SILENTLY if wrong:
#
#   1. tests/lib/tier.sh — resolution. A typo'd tier must fail loud, never become
#      smoke; an unreadable changed-file list must fail OPEN to full; the two
#      force-full switches must beat an explicit smoke. A wrong answer here makes
#      a gate run LESS than it should while still printing a pass.
#
#   2. Smoke still FIRES. A smoke subset that cannot see a defect in the file
#      that changed is a gate that went inert on exactly the runs it now owns.
#      So each tiered gate is run, for real, in a sandbox copy, at the smoke
#      tier, with a defect seeded in a CHANGED file — and must go red naming
#      that file. The portability case also seeds an identical defect in an
#      UNCHANGED file and asserts smoke did NOT scan it: that is what proves the
#      run was smoke and not a full sweep that happened to pass the assertion.
#      The lint-gates suite has no per-file input; its "defect" is a change to
#      one of its own subjects, which must escalate it to full.
#
#   3. bin/regression-tier.sh — the weekly workflow's logic. `run` must refuse
#      to call a sweep green unless it ran FULL with nothing skipped; `report`
#      must open the tracking issue, or comment on the open one, and fail loud
#      when gh fails. A reporter that swallows a gh error is a red week nobody
#      hears about — the #538/#571 shape the weekly tier exists to avoid.
#
# bash-3.2 clean (CLAUDE.md § Runtime policy).

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

TIER_LIB="$SCRIPT_DIR/lib/tier.sh"
REGRESSION="$REPO_ROOT/bin/regression-tier.sh"
REAL_BASH="$(command -v bash)"
# `report` runs regression-tier.sh with this suite's environment. Scrub the
# rate-limit wait so a caller who exported it cannot bend the default-60s
# assertions; the cases that exercise it set and unset it themselves.
unset REGRESSION_TIER_RATELIMIT_WAIT

WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

test_suite "Test tiers: smoke vs full + weekly regression tier (#1331)"

# resolve <env assignments...> — run tier_resolve under a CLEAN env plus the
# given assignments; prints "TIER rc" (rc is tier_resolve's status).
resolve() {
    command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL -uPREPUSH_CHANGED_FILES "$@" \
        "$REAL_BASH" -c '. "$1"; rc=0; tier_resolve 2>/dev/null || rc=$?; printf "%s %s" "$TEST_TIER" "$rc"' \
        _ "$TIER_LIB"
}

# --- 1. resolution ------------------------------------------------------------

test_resolution_table() {
    local list="$WORKDIR/changed.txt"
    command printf 'README.md\n' >"$list"
    assert_equals "full 0" "$(resolve)" "no signal -> full (just test, CI)"
    assert_equals "smoke 0" "$(resolve PREPUSH_CHANGED_FILES="$list")" "a narrowed run -> smoke"
    assert_equals "smoke 0" "$(resolve LIBRARIAN_TEST_TIER=smoke)" "explicit smoke -> smoke"
    assert_equals "full 0" "$(resolve LIBRARIAN_TEST_TIER=full PREPUSH_CHANGED_FILES="$list")" \
        "explicit full beats a narrowed run"
    assert_equals "full 0" "$(resolve LIBRARIAN_PREPUSH_FULL=1 LIBRARIAN_TEST_TIER=smoke)" \
        "LIBRARIAN_PREPUSH_FULL=1 beats an explicit smoke"
    assert_equals "full 0" "$(resolve PREPUSH_CHANGED_FILES="$WORKDIR/no-such-list.txt")" \
        "an unreadable changed-file list fails OPEN to full"
}

test_unknown_tier_fails_loud() {
    local err rc=0
    err="$(command env LIBRARIAN_TEST_TIER=smok "$REAL_BASH" -c '. "$1"; tier_resolve' _ "$TIER_LIB" 2>&1)" || rc=$?
    assert_equals "2" "$rc" "a typo'd tier exits 2, never silently smoke"
    assert_contains "$err" 'LIBRARIAN_TEST_TIER must be "smoke" or "full", got "smok"' "and names the bad value"
}

# escalate <changed path> <glob...> — TEST_TIER after a smoke resolve + escalate.
escalate() {
    local list="$WORKDIR/esc.txt"
    command printf '%s\n' "$1" >"$list"
    shift
    command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL PREPUSH_CHANGED_FILES="$list" \
        "$REAL_BASH" -c '. "$1"; shift; tier_resolve; tier_escalate_on "$@"; printf "%s" "$TEST_TIER"' \
        _ "$TIER_LIB" "$@"
}

test_escalation_on_a_changed_subject() {
    assert_equals "full" "$(escalate plugins/a/skills/s/patterns.py 'plugins/a/skills/s/*')" \
        "a changed subject escalates smoke to full"
    assert_equals "full" "$(escalate plugins/a/skills/s/deep/x.py 'plugins/a/skills/s/*')" \
        "the subject glob crosses directories"
    assert_equals "smoke" "$(escalate plugins/b/other.sh 'plugins/a/skills/s/*')" \
        "an unrelated change stays smoke"
}

test_smoke_corpus_is_changed_plus_canaries() {
    local out
    out="$("$REAL_BASH" -c '
        . "$1"
        printf "b/changed.sh\n" >"$2/sc.txt"
        PREPUSH_CHANGED_FILES="$2/sc.txt"
        corpus="/r/a/canary.sh
/r/b/changed.sh
/r/c/unchanged.sh"
        tier_smoke_corpus /r "$corpus" a/canary.sh gone/renamed.sh
        printf "%s|%s" "$(printf "%s" "$TIER_SCOPED" | tr "\n" ,)" "$TIER_MISSING_CANARIES"
    ' _ "$TIER_LIB" "$WORKDIR")"
    assert_equals "/r/a/canary.sh,/r/b/changed.sh,|gone/renamed.sh " "$out" \
        "smoke = changed + canaries, unchanged excluded, a missing canary recorded"
}

# --- 2. smoke still fires on a seeded defect -----------------------------------

# sandbox — a copy of the tree the gates read (plugins/, bin/, tests/lib/, the
# gate scripts, and the .github canary). Built once; each case seeds its own
# files under plugins/zz-seed-<case>/.
SANDBOX=""
sandbox() {
    [ -z "$SANDBOX" ] || return 0
    SANDBOX="$WORKDIR/repo"
    command mkdir -p "$SANDBOX/tests/lib" "$SANDBOX/.github/workflows"
    command cp -R "$REPO_ROOT/plugins" "$REPO_ROOT/bin" "$SANDBOX/"
    command cp "$SCRIPT_DIR"/lib/*.sh "$SANDBOX/tests/lib/"
    command cp "$SCRIPT_DIR/lint-shell-portability.sh" "$SCRIPT_DIR/validate-prescan-differential.sh" \
        "$SANDBOX/tests/"
    command cp -R "$SCRIPT_DIR/lint-shell-portability" "$SCRIPT_DIR/prescan-differential" "$SANDBOX/tests/"
    command cp "$REPO_ROOT/.github/workflows/ci.yml" "$SANDBOX/.github/workflows/"
    command find "$SANDBOX" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
}

test_portability_smoke_fires_on_a_changed_file() {
    sandbox
    local seed="$SANDBOX/plugins/zz-seed-port" list="$WORKDIR/port-changed.txt" out rc=0
    command mkdir -p "$seed"
    # The seed is a GNU-only regex (BSD grep has no -P), via the gate's own
    # documented exemption marker on THIS line — the seeded file carries none.
    command printf '#!/usr/bin/env bash\ngrep -P "x" "$1"\n' >"$seed/changed-defect.sh"   # lint-allow-gnu-regex: seeded fixture content, not executed
    command printf '#!/usr/bin/env bash\ngrep -P "x" "$1"\n' >"$seed/unchanged-defect.sh" # lint-allow-gnu-regex: seeded fixture content, not executed
    command printf 'plugins/zz-seed-port/changed-defect.sh\n' >"$list"
    out="$(command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL PREPUSH_CHANGED_FILES="$list" \
        "$REAL_BASH" "$SANDBOX/tests/lint-shell-portability.sh" 2>&1)" || rc=$?
    assert_equals "1" "$rc" "smoke portability goes red on the seeded defect"
    assert_contains "$out" "[SMOKE] Shell portability:" "the run was smoke"
    assert_true "command grep -E 'plugins/zz-seed-port/changed-defect\\.sh: no GNU-only regex constructs .*FAIL' >/dev/null <<<\"\$out\"" \
        "the FAIL names the changed file"
    assert_not_contains "$out" "unchanged-defect.sh" \
        "smoke did NOT scan the unchanged defect (proves the scope, not a full sweep)"
    assert_contains "$out" "tests/lib/harness.sh: bash-3.2 clean" "the canaries were scanned too"
}

test_differential_smoke_fires_on_a_changed_file() {
    command -v python3 >/dev/null 2>&1 &&
        python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null || {
        skip_test "python3>=3.11 not available — the differential skips itself"
        return 0
    }
    sandbox
    # A python port that agrees with bash everywhere EXCEPT on a file carrying
    # the marker: a divergence only an input in the diff corpus can expose. The
    # scanner's own dir is not on the changed list, so this stays smoke.
    local tool="$SANDBOX/plugins/review-audit/skills/check-docs-deadlinks"
    command cat >"$tool/patterns.py" <<'PY'
import os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
env = dict(os.environ, PATTERNS_FORCE_BASH="1")
sys.stdout.write(subprocess.run(["bash", os.path.join(here, "patterns.sh")] + sys.argv[1:],
                                env=env, capture_output=True, text=True).stdout)
for path in open(sys.argv[1]).read().split("\n"):
    try:
        if "SEEDED_DIVERGENCE_1331" in open(path).read():
            print(path + "\t1\tseeded\tdivergence\tHIGH")
    except OSError:
        pass
PY
    local seed="$SANDBOX/plugins/zz-seed-diff" list="$WORKDIR/diff-changed.txt" out rc=0
    command mkdir -p "$seed"
    command printf 'SEEDED_DIVERGENCE_1331\n' >"$seed/changed.md"
    command printf 'SEEDED_DIVERGENCE_1331\n' >"$seed/unchanged.md"
    command printf 'plugins/zz-seed-diff/changed.md\n' >"$list"
    out="$(command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL PREPUSH_CHANGED_FILES="$list" \
        "$REAL_BASH" "$SANDBOX/tests/validate-prescan-differential.sh" 2>&1)" || rc=$?
    assert_equals "1" "$rc" "smoke differential goes red on the seeded divergence"
    assert_contains "$out" "[SMOKE] Pre-scan differential:" "the run was smoke"
    assert_contains "$out" "zz-seed-diff/changed.md" "the diff names the changed file"
    assert_not_contains "$out" "zz-seed-diff/unchanged.md" \
        "smoke did NOT diff the unchanged file (proves the scope, not a full sweep)"
}

# The lint-gates suite has no per-file input: its smoke drops only the
# whole-tree shellcheck sweep. Its "seeded defect" is a change to one of its own
# subjects, which must escalate it to full. Asserted against the gate's REAL
# escalate call, sliced from its source, so a glob dropped there fails here.
test_lint_gates_escalate_on_a_changed_subject() {
    local call subj tier
    call="$(command sed -n '/^tier_escalate_on /,/[^\\]$/p' "$SCRIPT_DIR/validate-lint-gates.sh")"
    assert_contains "$call" "tests/lint-shellcheck.sh" "the escalate call was sliced (non-vacuity)"
    for subj in tests/lint-shellcheck.sh tests/lint-python.sh justfile ruff.toml bin/ruff-version.sh \
        .devcontainer/post-create.sh tests/validate-lint-gates.sh; do
        command printf '%s\n' "$subj" >"$WORKDIR/lg.txt"
        tier="$(command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL PREPUSH_CHANGED_FILES="$WORKDIR/lg.txt" \
            "$REAL_BASH" -c '. "$1"; tier_resolve; eval "$2"; printf "%s" "$TEST_TIER"' _ "$TIER_LIB" "$call")"
        assert_equals "full" "$tier" "a change to $subj escalates lint-gate integrity to full"
    done
    command printf 'plugins/x/unrelated.sh\n' >"$WORKDIR/lg.txt"
    tier="$(command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL PREPUSH_CHANGED_FILES="$WORKDIR/lg.txt" \
        "$REAL_BASH" -c '. "$1"; tier_resolve; eval "$2"; printf "%s" "$TEST_TIER"' _ "$TIER_LIB" "$call")"
    assert_equals "smoke" "$tier" "an unrelated change keeps lint-gate integrity smoke"
}

# escalate_call <changed-path> <call> — the tier a gate's own escalate call picks.
# The differential's scanner globs are computed at run time, so they are empty here.
escalate_call() {
    command printf '%s\n' "$1" >"$WORKDIR/escalate-call.txt"
    command env -uLIBRARIAN_TEST_TIER -uLIBRARIAN_PREPUSH_FULL PREPUSH_CHANGED_FILES="$WORKDIR/escalate-call.txt" \
        "$REAL_BASH" -c '. "$1"; scanner_dir_globs=(); tier_resolve; eval "$2"; printf "%s" "$TEST_TIER"' _ "$TIER_LIB" "$2"
}

# The differential's own files, fragments included, escalate it too.
test_differential_escalates_on_a_changed_fragment() {
    local call subj tier want
    call="$(command sed -n '/^tier_escalate_on /,/[^\\]$/p' "$SCRIPT_DIR/validate-prescan-differential.sh")"
    assert_contains "$call" "tests/lib/tier.sh" "the escalate call was sliced (non-vacuity)"
    for subj in tests/validate-prescan-differential.sh tests/prescan-differential/10-list-line-endings.sh \
        plugins/x/unrelated.sh; do
        want=full
        [ "$subj" != plugins/x/unrelated.sh ] || want=smoke
        tier="$(escalate_call "$subj" "$call")"
        assert_equals "$want" "$tier" "a change to $subj runs the differential in the $want tier"
    done
}

# So do the portability gate's (#1864).
test_portability_escalates_on_a_changed_fragment() {
    local call subj tier want
    call="$(command grep '^tier_escalate_on ' "$SCRIPT_DIR/lint-shell-portability.sh")"
    assert_contains "$call" "tests/lib/tier.sh" "the escalate call was sliced (non-vacuity)"
    for subj in tests/lint-shell-portability.sh tests/lint-shell-portability/10-pipe-grep-q.sh \
        plugins/x/unrelated.sh; do
        want=full
        [ "$subj" != plugins/x/unrelated.sh ] || want=smoke
        tier="$(escalate_call "$subj" "$call")"
        assert_equals "$want" "$tier" "a change to $subj runs the portability gate in the $want tier"
    done
}

# --- 3. bin/regression-tier.sh ------------------------------------------------

# stub_gate <name> <body> — a fake gate script.
stub_gate() {
    command printf '#!/usr/bin/env bash\n%s\n' "$2" >"$WORKDIR/$1"
    command printf '%s' "$WORKDIR/$1"
}

run_tier() {
    RT_RC=0
    RT_OUT="$("$REAL_BASH" "$REGRESSION" run "$1" 2>&1)" || RT_RC=$?
}

test_run_accepts_only_a_full_clean_sweep() {
    local g
    g="$(stub_gate ok.sh 'echo "[FULL] x: y"; echo "  Skipped: 0"')"
    run_tier "$g"
    assert_equals "0" "$RT_RC" "a full sweep with nothing skipped is green"

    g="$(stub_gate red.sh 'echo "[FULL] x: y"; echo "  Skipped: 0"; exit 1')"
    run_tier "$g"
    assert_equals "1" "$RT_RC" "a failing sweep is red"

    g="$(stub_gate smoke.sh 'echo "[SMOKE] x: y"; echo "  Skipped: 0"')"
    run_tier "$g"
    assert_equals "1" "$RT_RC" "a sweep that ran SMOKE is red, never the weekly pass"
    assert_contains "$RT_OUT" "no [FULL] tier line" "and says why"

    g="$(stub_gate skip.sh 'echo "[FULL] x: y"; echo "  Skipped: 2"')"
    run_tier "$g"
    assert_equals "1" "$RT_RC" "a sweep with skipped cases is red"

    g="$(stub_gate nocount.sh 'echo "[FULL] x: y"')"
    run_tier "$g"
    assert_equals "1" "$RT_RC" "a sweep with no Skipped: count is red"

    run_tier "$WORKDIR/does-not-exist.sh"
    assert_equals "2" "$RT_RC" "a missing gate script is a hard error"
}

test_run_forces_full_and_clears_inherited_scope() {
    local g out
    g="$(stub_gate env.sh 'echo "TIER=${LIBRARIAN_TEST_TIER:-} SCOPE=${PREPUSH_CHANGED_FILES:-none} PF=${LIBRARIAN_PREPUSH_FULL:-none}"; echo "[FULL] x"; echo "Skipped: 0"')"
    out="$(LIBRARIAN_TEST_TIER=smoke PREPUSH_CHANGED_FILES=/tmp/x LIBRARIAN_PREPUSH_FULL=0 \
        "$REAL_BASH" "$REGRESSION" run "$g" 2>&1)"
    assert_contains "$out" "TIER=full SCOPE=none PF=none" \
        "run forces LIBRARIAN_TEST_TIER=full and clears every inherited scope input"
}

# gh_stub <dir> <list-behaviour> <write-behaviour> — a gh that logs its argv.
#   list: "none" (no match) | "<N>" (open issue N) | "fail" | "junk"
#         | "late:<N>" (no match on the first lookup, issue N on every later one:
#           a create that landed server-side but reported failure)
#         | "latefail" (no match on the first lookup, a gh error on every later one)
#   write: "ok" (every write succeeds)
#          | "fail" (an HTTP 403 on every write: auth/permission, never retried)
#          | "fail500" (an HTTP 500 on every write: non-auth, retried once)
#          | "nolabel" (a create carrying --label fails, as when a hard-coded
#            label was renamed or deleted; an unlabelled one succeeds)
#          | "nolabel-multi" (as nolabel, but gh's error is a blank line then
#            two lines, the first carrying a backtick and an @mention)
#          | "nolabel-nocomment" (as nolabel, and every comment fails too)
#          | "msg" (every write fails with the text of <dir>/err)
#          | "nolabel-msg" (a labelled create fails with <dir>/err; the rest succeed)
# Every SUCCESSFUL call also writes gh's multi-line `hint:` block to stderr, as
# gh >= 2.106 does, so a lookup that parses stderr fails the ordinary cases (#1302).
# The dir also gets a `sleep` that logs "sleep <args>" to calls.log and returns
# at once, so the rate-limit backoff is asserted without waiting for it.
gh_stub() {
    command mkdir -p "$1"
    command cat >"$1/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$1/calls.log"
trap '[ \$? -ne 0 ] || printf "hint: use this instead of polling:\n    gh event listen --resource x\n" >&2' EXIT
case "\$1 \$2" in
    "issue list")
        case "$2" in
            none) exit 0 ;;
            fail) echo "HTTP 502" >&2; exit 1 ;;
            junk) echo "not-a-number"; exit 0 ;;
            late:*)
                if [ -f "$1/listed" ]; then echo "${2#late:}"; else : >"$1/listed"; fi
                exit 0 ;;
            latefail)
                if [ -f "$1/listed" ]; then echo "HTTP 502" >&2; exit 1; fi
                : >"$1/listed"; exit 0 ;;
            *) echo "$2"; exit 0 ;;
        esac ;;
    "issue create"|"issue comment")
        [ "$3" = msg ] && { cat "$1/err" >&2; exit 1; }
        if [ "$3" = nolabel-msg ]; then
            case " \$* " in
                *" --label "*) cat "$1/err" >&2; exit 1 ;;
            esac
            echo "https://example.invalid/issues/99"; exit 0
        fi
        if [ "$3" = nolabel-multi ]; then
            case " \$* " in
                *" --label "*) printf '\nfirst \`@someone\` line\nsecond-err-line\n' >&2; exit 1 ;;
            esac
            echo "https://example.invalid/issues/99"; exit 0
        fi
        if [ "$3" = nolabel-nocomment ]; then
            [ "\$2" = comment ] && { echo "HTTP 500" >&2; exit 1; }
            case " \$* " in
                *" --label "*) echo "could not add label: 'type/chore' not found" >&2; exit 1 ;;
            esac
            echo "https://example.invalid/issues/99"; exit 0
        fi
        if [ "$3" = nolabel ]; then
            case " \$* " in
                *" --label "*) echo "could not add label: 'type/chore' not found" >&2; exit 1 ;;
            esac
            echo "https://example.invalid/issues/99"; exit 0
        fi
        [ "$3" = fail500 ] && { echo "HTTP 500: Internal Server Error" >&2; exit 1; }
        [ "$3" = ok ] || { echo "HTTP 403" >&2; exit 1; }
        echo "https://example.invalid/issues/99"; exit 0 ;;
esac
exit 3
EOF
    command printf '#!/usr/bin/env bash\nprintf "sleep %%s\\n" "$*" >>"%s/calls.log"\n' "$1" >"$1/sleep"
    command chmod +x "$1/gh" "$1/sleep"
    : >"$1/calls.log"
}

report() {
    RP_RC=0
    RP_OUT="$(PATH="$1:$PATH" "$REAL_BASH" "$REGRESSION" report --run-url https://run/1 \
        --failed "validate-x(failure)" --ref main --sha abc --event schedule 2>&1)" || RP_RC=$?
    RP_LOG="$(command cat "$1/calls.log")"
}

test_report_opens_then_comments() {
    local d="$WORKDIR/gh-open"
    gh_stub "$d" none ok
    command mkdir -p "$d/tmp"
    TMPDIR="$d/tmp" report "$d"
    assert_equals "0" "$RP_RC" "no open tracking issue -> opened"
    assert_equals "" "$(command ls -A "$d/tmp")" "the lookup leaves no temp file for gh's stderr"
    assert_contains "$RP_LOG" "issue create --title Weekly regression tier is red --label type/chore,component/tests" \
        "it creates the issue with the fixed title and labels"
    assert_contains "$RP_LOG" "validate-x(failure)" "the body names the failed gate"
    assert_contains "$RP_LOG" "https://run/1" "the body links the run"
    assert_not_contains "$RP_LOG" "issue comment" "and does not also comment"
    assert_contains "$RP_OUT" "opened tracking issue" "and reports what it did"

    d="$WORKDIR/gh-comment"
    gh_stub "$d" 42 ok
    report "$d"
    assert_equals "0" "$RP_RC" "an open tracking issue -> commented"
    assert_contains "$RP_LOG" "issue comment 42 --body" "it comments on #42"
    assert_not_contains "$RP_LOG" "issue create" "and never opens a duplicate"
    assert_contains "$RP_OUT" "commented on tracking issue #42" "and reports what it did"
}

# No temp file for gh's stderr must not stop the red week being filed (#1302).
test_report_files_without_a_temp_file() {
    local d="$WORKDIR/gh-no-mktemp"
    gh_stub "$d" none ok
    command printf '#!/usr/bin/env bash\ncase "$*" in *regression-tier*) : >"%s"; exit 1 ;; esac\nexec "%s" "$@"\n' \
        "$d/refused" "$(command -v mktemp)" >"$d/mktemp"
    command chmod +x "$d/mktemp"
    report "$d"
    assert_file_exists "$d/refused" "the mktemp stub refused the lookup's temp file"
    assert_equals "0" "$RP_RC" "no temp file -> still opened"
    assert_contains "$RP_LOG" "issue create" "and the issue is created"
}

# A renamed/deleted hard-coded label must not stop the red week being filed
# (#1337): the reporter retries unlabelled and says why in the body.
test_report_falls_back_when_labels_are_rejected() {
    local d="$WORKDIR/gh-nolabel" first second
    gh_stub "$d" none nolabel
    report "$d"
    assert_equals "0" "$RP_RC" "rejected labels -> the issue is still opened"
    assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
        "one labelled attempt, then one unlabelled retry"
    first="$(command grep -n '^issue create' "$d/calls.log" | command head -n1 | command cut -d: -f1)"
    second="$(command grep -n '^issue create' "$d/calls.log" | command tail -n1 | command cut -d: -f1)"
    assert_contains "$(command sed -n "${first}p" "$d/calls.log")" "--label type/chore,component/tests" \
        "the first attempt carries the labels"
    assert_not_contains "$(command sed -n "${second},\$p" "$d/calls.log")" "--label" \
        "the retry carries no labels"
    assert_contains "$(command sed -n "${second},\$p" "$d/calls.log")" \
        "creating this issue with labels \`type/chore,component/tests\` failed" \
        "the retried body notes the label failure"
    assert_contains "$(command sed -n "${second},\$p" "$d/calls.log")" \
        "(gh: \`could not add label: 'type/chore' not found\`)" \
        "and quotes gh's own error, so the operator sees which label"
    assert_contains "$(command sed -n "${second},\$p" "$d/calls.log")" "re-create it" \
        "a non-rate-limit failure keeps the label advice (#1337)"
    assert_equals "0" "$(command grep -c '^sleep' "$d/calls.log")" \
        "a non-rate-limit failure retries without a backoff"
    assert_not_contains "$RP_OUT" "rate limited; waiting" "and announces no wait"
    assert_not_contains "$(command sed -n "${first},$((second - 1))p" "$d/calls.log")" \
        "opened unlabelled" "the first (labelled) attempt carries no fallback note"
    assert_contains "$RP_OUT" "WARNING: gh issue create with labels type/chore,component/tests failed (could not add label" \
        "the failed create is announced on stderr with gh's error"
    assert_contains "$RP_OUT" "retrying unlabelled" "and so is the retry"
    assert_contains "$RP_OUT" "opened tracking issue (unlabelled)" "and reports it opened unlabelled"

    # gh's error is quoted into the issue body, so a runaway line is capped.
    local long
    long="$(command printf 'x%.0s' $(command seq 1 500))"
    d="$WORKDIR/gh-nolabel-long"
    gh_stub "$d" none nolabel
    command sed -i.bak "s/could not add label: 'type\/chore' not found/$long/" "$d/gh"
    report "$d"
    assert_equals "0" "$RP_RC" "a long gh error still opens the issue"
    assert_not_contains "$(command cat "$d/calls.log")" "$long" "the quoted gh error is not embedded whole"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`${long:0:200}...\`)" "it is capped at 200 chars, marked"

    # A multi-line gh error is reduced to its first non-blank line.
    d="$WORKDIR/gh-nolabel-multi"
    gh_stub "$d" none nolabel-multi
    report "$d"
    assert_equals "0" "$RP_RC" "a multi-line gh error still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`first '@someone' line\`)" \
        "only the first non-blank line is quoted, in a code span its backticks cannot close"
    assert_not_contains "$(command cat "$d/calls.log")" "second-err-line" "and the rest is not embedded"

    # Control characters and invisible format characters are stripped before
    # quoting (#1365). The fixture is generated as REAL bytes by printf from octal
    # escapes, never written as backslash text, which could not match itself.
    # It contains: a CR-only line (must count as blank); a CR and a TAB between
    # words (each becomes a space, so the words stay apart); SOH, BS, VT, FF,
    # SO, ESC, US and DEL (deleted; SOH, BS, VT, FF, SO and US are the edges of
    # the tr class's ranges around NUL, TAB/LF and CR; NUL itself cannot be
    # held in a shell variable); two invalid-UTF-8 splices that rejoin into
    # U+200B once their inner sequence is deleted, so a single sed pass would
    # leak it; a lone invalid byte \377, which must not empty the line; EVERY
    # multi-byte sequence the strip enumerates (C1 U+0080-009F, zero-width
    # U+200B-200F, bidi U+202A-202E, isolates U+2066-2069, BOM U+FEFF,
    # U+061C, U+2060, and the other invisible Cf characters of #1807),
    # written out here independently of the script, so dropping or mistyping
    # any one entry fails; and two characters that must survive: e-acute
    # (\303\251) and U+00A0 NBSP (\302\240), the neighbour just past the C1
    # range.
    local stripped='' o
    for o in 200 201 202 203 204 205 206 207 210 211 212 213 214 215 216 217 \
        220 221 222 223 224 225 226 227 230 231 232 233 234 235 236 237; do
        stripped="${stripped} \\302\\${o}"
    done
    stripped="${stripped} \\342\\200\\213 \\342\\200\\214 \\342\\200\\215 \\342\\200\\216 \\342\\200\\217"
    stripped="${stripped} \\342\\200\\252 \\342\\200\\253 \\342\\200\\254 \\342\\200\\255 \\342\\200\\256"
    stripped="${stripped} \\342\\201\\246 \\342\\201\\247 \\342\\201\\250 \\342\\201\\251 \\357\\273\\277"
    stripped="${stripped} \\330\\234 \\342\\201\\240"
    # #1807: soft hyphen, U+180E, invisible operators, deprecated controls,
    # annotation, shorthand and musical controls, then the tag block.
    for o in 302\\255 341\\240\\216 342\\201\\{241,242,243,244,252,253,254,255,256,257} \
        357\\277\\{271,272,273} 360\\233\\262\\{240,241,242,243} \
        360\\235\\205\\{263,264,265,266,267,270,271,272} \
        363\\240\\{200,201}\\2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7}; do
        stripped="${stripped} \\$o"
    done
    local seq fix='' eacute nbsp ff
    eacute="$(command printf '\303\251')" nbsp="$(command printf '\302\240')"
    ff="$(command printf '\377')"
    for seq in $stripped; do fix="${fix}${seq}"; done
    d="$WORKDIR/gh-nolabel-ctrl"
    gh_stub "$d" none nolabel-msg
    command printf "\\r\\nbad\\rlabel\\tnot\\001\\010\\013\\014\\016\\037\\177 \\033[31mred\\033[0m caf\\303\\251${fix}\\342\\200\\302\\200\\213\\342\\342\\200\\213\\200\\213\\302\\240end \\377 tail\\n" >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "a gh error carrying control characters still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`bad label not [31mred[0m caf${eacute}${nbsp}end ${ff} tail\`)" \
        "CR-only line skipped; CR/TAB become spaces; C0, DEL and every enumerated sequence stripped; e-acute and NBSP survive"
    assert_contains "$RP_OUT" "failed (bad label not [31mred[0m caf${eacute}${nbsp}end ${ff} tail)" \
        "the stderr warning quotes the same stripped line"
    _assert_stripped() { # <label> <char>
        assert_not_contains "$(command cat "$d/calls.log")" "$2" "no $1 reaches the issue body"
        assert_not_contains "$RP_OUT" "$2" "no $1 reaches the CI log"
    }
    _assert_stripped CR "$(command printf '\r')"
    _assert_stripped TAB "$(command printf '\t')"
    _assert_stripped SOH "$(command printf '\001')"
    _assert_stripped BS "$(command printf '\010')"
    _assert_stripped VT "$(command printf '\013')"
    _assert_stripped FF "$(command printf '\014')"
    _assert_stripped SO "$(command printf '\016')"
    _assert_stripped ESC "$(command printf '\033')"
    _assert_stripped US "$(command printf '\037')"
    _assert_stripped DEL "$(command printf '\177')"
    for seq in $stripped; do
        _assert_stripped "$seq" "$(command printf "$seq")"
    done

    # The variation selectors (#1828): U+E0100-E01EF and any run go, even one split
    # by U+200B, and so does one after a space. A single U+FE0F after a visible
    # character stays, because it can change how that character is drawn.
    d="$WORKDIR/gh-nolabel-vs"
    gh_stub "$d" none nolabel-msg
    command printf 'a\363\240\204\200b\363\240\207\257c\357\270\217\357\270\216d\357\270\217\342\200\213\363\240\204\200e \357\270\217f\357\270\217g\n' >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "a gh error carrying variation selectors still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`abcde f$(command printf '\357\270\217')g\`)" \
        "hidden selectors are stripped and a single one after a visible character is kept"

    # The fillers (#1837): a run goes, alone or mixed with selectors, and one alone
    # stays, because it occurs in real text.
    d="$WORKDIR/gh-nolabel-filler"
    gh_stub "$d" none nolabel-msg
    command printf 'a\315\217\342\240\200b\343\205\244\357\270\217c\342\240\200\342\200\213\341\205\237d\342\240\200e\n' >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "a gh error carrying fillers still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`abcd$(command printf '\342\240\200')e\`)" \
        "a run of fillers is stripped and a single one is kept"

    # A gh error with no visible ASCII text quotes a placeholder, never an empty
    # code span that reads as "no error". This pins the placeholder only: none
    # of these bytes is in [!-~], so line selection rejects them whether or not
    # the strip ran. The stripping itself is pinned by the case above.
    d="$WORKDIR/gh-nolabel-allctrl"
    gh_stub "$d" none nolabel-msg
    command printf '\r\n\033\357\273\277\342\200\256\t\n' >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "a gh error with no printable text still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`(no printable text in gh error)\`)" \
        "an all-stripped gh error is quoted as a placeholder"
    assert_not_contains "$(command cat "$d/calls.log")" "(gh: \`\`)" "never as an empty code span"

    # A first line of only kept invisible characters (NBSP, U+3000 ideographic
    # space) is not the message: the first line with visible text is quoted.
    d="$WORKDIR/gh-nolabel-nbsp"
    gh_stub "$d" none nolabel-msg
    command printf '\302\240 \343\200\200\nreal label error\n' >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "a gh error led by an invisible-only line still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`real label error\`)" \
        "an invisible-only first line is skipped for the first visible one"

    # The accepted trade-off of that selection, pinned so it cannot change by
    # accident: a line of visible text with no visible ASCII character (a
    # localized error) is not selected, so the placeholder is quoted. gh's
    # errors are ASCII, so this costs a message gh does not emit.
    d="$WORKDIR/gh-nolabel-nonascii"
    gh_stub "$d" none nolabel-msg
    command printf '\303\251\303\251\n' >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "a gh error with only non-ASCII text still opens the issue"
    assert_contains "$(command cat "$d/calls.log")" "(gh: \`(no printable text in gh error)\`)" \
        "a non-ASCII-only gh error is quoted as the placeholder"
}

# A labelled create that LANDED server-side but reported failure (a timeout on
# the response) must not be retried into a duplicate: the reporter looks again
# and comments on the issue it finds.
test_report_rechecks_before_retrying() {
    local d="$WORKDIR/gh-late"
    gh_stub "$d" late:77 nolabel
    report "$d"
    assert_equals "0" "$RP_RC" "the issue that landed is used -> reported"
    assert_equals "1" "$(command grep -c '^issue create' "$d/calls.log")" \
        "no unlabelled retry once the lookup finds the issue"
    assert_equals "2" "$(command grep -c '^issue list' "$d/calls.log")" "it looked up the title twice"
    assert_contains "$RP_LOG" "issue comment 77 --body" "it comments on the issue that landed"
    assert_contains "$RP_OUT" "commented on tracking issue #77" "and reports what it did"
    assert_contains "$(command grep '^issue list' "$d/calls.log" | command head -n1)" "--search" \
        "the first lookup narrows by search"
    assert_not_contains "$(command grep '^issue list' "$d/calls.log" | command tail -n1)" "--search" \
        "the re-check bypasses the eventually consistent search index"
    assert_contains "$RP_OUT" "#77 exists despite the failed create; commenting instead" \
        "the switch to commenting is announced on stderr"
    assert_not_contains "$RP_OUT" "retrying unlabelled" "and no retry is announced"
    assert_not_contains "$(command sed -n '/^issue comment/,$p' "$d/calls.log")" "opened unlabelled" \
        "the comment on the landed issue carries no unlabelled-fallback note"

    # The re-check's own failures stay loud and never fall through to a retry.
    d="$WORKDIR/gh-latefail"
    gh_stub "$d" latefail nolabel
    report "$d"
    assert_equals "2" "$RP_RC" "a failed re-check exits 2"
    assert_contains "$RP_OUT" "failed (could not add label: 'type/chore' not found)" \
        "and the create error is logged before the re-check's own failure"
    assert_equals "1" "$(command grep -c '^issue create' "$d/calls.log")" "and does not retry blind"
    d="$WORKDIR/gh-late-nocomment"
    gh_stub "$d" late:77 nolabel-nocomment
    report "$d"
    assert_equals "2" "$RP_RC" "a failed comment on the issue that landed exits 2"
    assert_equals "1" "$(command grep -c '^issue create' "$d/calls.log")" "and does not retry into a duplicate"
}

# An auth/permission failure fails every create alike (#1364): no re-check, no
# retry, and nothing in the error that points the operator at the labels.
test_report_does_not_retry_an_auth_failure() {
    local d="$WORKDIR/gh-auth"
    gh_stub "$d" none fail
    report "$d"
    assert_equals "2" "$RP_RC" "an HTTP 403 create exits 2"
    assert_equals "1" "$(command grep -c '^issue create' "$d/calls.log")" \
        "an auth failure is not retried"
    assert_equals "1" "$(command grep -c '^issue list' "$d/calls.log")" \
        "and runs no duplicate re-check lookup"
    assert_contains "$RP_OUT" "auth/permission error" "the error names the real cause"
    assert_contains "$RP_OUT" "HTTP 403" "and quotes gh's own error"
    assert_contains "$RP_OUT" "the labels are not the cause" "and clears the labels explicitly"
    assert_not_contains "$RP_OUT" "with labels" "no label-failure warning is printed"
    assert_not_contains "$RP_OUT" "retrying unlabelled" "no retry is announced"
    assert_not_contains "$RP_OUT" "labelled (" "no labelled/unlabelled framing"

    # Any OTHER failure still retries, and the twice-failed error blames neither
    # attempt's labels.
    d="$WORKDIR/gh-500"
    gh_stub "$d" none fail500
    report "$d"
    assert_equals "2" "$RP_RC" "an HTTP 500 on both creates exits 2"
    assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
        "a non-auth failure is still retried unlabelled"
    assert_contains "$RP_OUT" "failed twice (with and without labels); first error: HTTP 500" \
        "the final error says both attempts failed and quotes the first"
    assert_contains "$RP_OUT" "retry error: HTTP 500" "and quotes the retry's error"
    assert_not_contains "$RP_OUT" "labelled (" "and drops the label-blaming framing"
    assert_equals "0" "$(command grep -c '^sleep' "$d/calls.log")" \
        "and an HTTP 500 is retried without the rate-limit backoff"
    assert_not_contains "$RP_OUT" "rate limited; waiting" "or announces one"

    # Every auth/permission signal, one message per pattern, so dropping or
    # mistyping any single arm fails here (gh's real wording where known).
    local i=0 msg
    for msg in "HTTP 401" "Bad credentials" "BAD CREDENTIALS" \
        "To get started with GitHub CLI, please run:  gh auth login" \
        "GraphQL: Resource not accessible by integration (createIssue)" \
        "the 'o/r' repository has disabled issues"; do
        i=$((i + 1))
        d="$WORKDIR/gh-auth-$i"
        gh_stub "$d" none msg
        printf '%s\n' "$msg" >"$d/err"
        report "$d"
        assert_equals "2" "$RP_RC" "auth signal '$msg' exits 2"
        assert_equals "1" "$(command grep -c '^issue create' "$d/calls.log")" \
            "auth signal '$msg' is not retried"
        assert_equals "1" "$(command grep -c '^issue list' "$d/calls.log")" \
            "auth signal '$msg' runs no re-check lookup"
        assert_contains "$RP_OUT" "auth/permission error" "auth signal '$msg' names the real cause"
        assert_not_contains "$RP_OUT" "with labels" "auth signal '$msg' prints no label-failure warning"
        assert_equals "0" "$(command grep -c '^sleep' "$d/calls.log")" \
            "auth signal '$msg' does not wait"
    done

    # Matched on the WHOLE output, not the quoted first line (#1378). An auth
    # signal below a preamble still fails at once; and a rate limit on line 2
    # beats the HTTP 403 on line 1, so precedence is judged on every line.
    d="$WORKDIR/gh-auth-line2"
    gh_stub "$d" none msg
    printf '%s\n' "Error creating issue:" "GraphQL: Resource not accessible by integration (createIssue)" >"$d/err"
    report "$d"
    assert_equals "2" "$RP_RC" "an auth signal on line 2 exits 2"
    assert_equals "1" "$(command grep -c '^issue create' "$d/calls.log")" \
        "an auth signal on line 2 is not retried"
    assert_contains "$RP_OUT" "auth/permission error" "an auth signal on line 2 names the real cause"
    d="$WORKDIR/gh-ratelimit-line2"
    gh_stub "$d" none nolabel-msg
    printf '%s\n' "HTTP 403" "You have exceeded a secondary rate limit." >"$d/err"
    report "$d"
    assert_equals "0" "$RP_RC" "HTTP 403 then a rate limit on line 2 is retried and opens"
    assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
        "a rate limit on line 2 outranks the HTTP 403 on line 1"
    assert_not_contains "$RP_OUT" "auth/permission error" "and is not reported as auth"
    assert_equals "1" "$(command grep -c '^sleep 60$' "$d/calls.log")" \
        "a rate limit on line 2 still sets the backoff"
    # The note names the rate limit; the quoted gh text is the first visible
    # line (label_err's rule), so here it is the bare "HTTP 403".
    assert_contains "$RP_LOG" "hit a GitHub" "a rate limit on line 2 gets the rate-limit note"
    assert_contains "$RP_LOG" "(gh: \`HTTP 403\`)" "and quotes gh's first line"

    # A rate limit is ALSO an HTTP 403, but transient: it must take the retry
    # path, after a backoff. Primary, secondary, abuse, any capitalisation, and
    # the wording that never says "rate limit", so narrowing the arm (or
    # matching case-sensitively) fails here; in this stub the retry lands.
    i=0
    for msg in "HTTP 403: You have exceeded a secondary rate limit." \
        "HTTP 403: API rate limit exceeded for installation ID 1." \
        "HTTP 403: Rate limit exceeded" \
        "HTTP 403: API Rate Limit Exceeded" \
        "HTTP 403: You have triggered an Abuse Detection mechanism."; do
        i=$((i + 1))
        d="$WORKDIR/gh-ratelimit-$i"
        gh_stub "$d" none nolabel-msg
        printf '%s\n' "$msg" >"$d/err"
        report "$d"
        assert_equals "0" "$RP_RC" "rate limit '$msg' is retried and the issue still opens"
        assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
            "rate limit '$msg' is retried unlabelled"
        assert_not_contains "$RP_OUT" "auth/permission error" "rate limit '$msg' is not reported as auth"
        assert_equals "2" "$(command grep -c '^issue list' "$d/calls.log")" \
            "rate limit '$msg' still re-checks for a landed issue before retrying"
        assert_equals "1" "$(command grep -c '^sleep 60$' "$d/calls.log")" \
            "rate limit '$msg' waits the default 60s once"
        assert_contains "$RP_OUT" "WARNING: rate limited; waiting 60s before retrying" \
            "rate limit '$msg' announces the wait"
        assert_equals "sleep" "$(command grep -E '^(sleep|issue list)' "$d/calls.log" | command sed -n 2p | command cut -d' ' -f1)" \
            "rate limit '$msg' waits BEFORE the re-check and retry"
        assert_contains "$RP_LOG" "(gh: \`$msg\`)" "rate limit '$msg': the filed body quotes gh's error"
        assert_contains "$RP_LOG" "hit a GitHub" "rate limit '$msg': the note names the rate limit"
        assert_not_contains "$RP_LOG" "re-create it" "rate limit '$msg': the note does not blame the labels"
    done

    # A bare "try again" (no "rate limit" wording) earns the backoff, but is an
    # unknown cause: the filed note must not claim a rate limit, and keeps the
    # neutral #1337 label advice. GitHub's own secondary-limit phrasing and a
    # 5xx "try again later" both take this path.
    for msg in "HTTP 403: Please wait a few minutes before you try again." \
        "HTTP 502: Server Error. Please Try Again later."; do
        i=$((i + 1))
        d="$WORKDIR/gh-tryagain-$i"
        gh_stub "$d" none nolabel-msg
        printf '%s\n' "$msg" >"$d/err"
        report "$d"
        assert_equals "0" "$RP_RC" "'$msg' is retried and the issue still opens"
        assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
            "'$msg' is retried unlabelled"
        assert_not_contains "$RP_OUT" "auth/permission error" "'$msg' is not reported as auth"
        assert_equals "1" "$(command grep -c '^sleep 60$' "$d/calls.log")" \
            "'$msg' waits the default 60s once"
        assert_contains "$RP_LOG" "(gh: \`$msg\`)" "'$msg': the filed body quotes gh's error"
        assert_not_contains "$RP_LOG" "hit a GitHub" "'$msg': the note does not claim a rate limit"
        assert_contains "$RP_LOG" "re-create it" "'$msg': the note keeps the neutral label advice"
    done

    # The wait is env-tunable and bounded (boundaries 0 and 300/301 included),
    # and a set-but-empty or non-integer value warns and falls back to 60.
    local spec val want
    for spec in "5:5" "0:0" "300:300" "301:300" "0900:300" "007:7" \
        "99999999999999999999:300" "junk:60" ":60"; do
        val="${spec%%:*}" want="${spec#*:}"
        d="$WORKDIR/gh-ratelimit-wait-${val:-empty}"
        gh_stub "$d" none nolabel-msg
        printf '%s\n' "HTTP 403: You have exceeded a secondary rate limit." >"$d/err"
        export REGRESSION_TIER_RATELIMIT_WAIT="$val"
        report "$d"
        unset REGRESSION_TIER_RATELIMIT_WAIT
        assert_equals "0" "$RP_RC" "WAIT='$val' still files the issue"
        assert_equals "sleep $want" "$(command grep '^sleep' "$d/calls.log")" "WAIT='$val' sleeps ${want}s"
        assert_contains "$RP_OUT" "rate limited; waiting ${want}s before retrying" \
            "WAIT='$val' announces the wait it actually takes"
        case "$val" in
            junk | '') assert_contains "$RP_OUT" "is not a whole number of seconds" "WAIT='$val' is warned about" ;;
            *) assert_not_contains "$RP_OUT" "is not a whole number" "WAIT='$val' is accepted silently" ;;
        esac
    done

    # The likely real outcome inside a rate-limit window: the immediate retry
    # is limited too. Still loud, still no auth or label blame.
    d="$WORKDIR/gh-ratelimit-twice"
    gh_stub "$d" none msg
    printf '%s\n' "HTTP 403: You have exceeded a secondary rate limit." >"$d/err"
    report "$d"
    assert_equals "2" "$RP_RC" "a rate limit on both creates exits 2"
    assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
        "a rate-limited create is retried once"
    assert_contains "$RP_OUT" "failed twice (with and without labels)" \
        "and the final error says both attempts failed"
    assert_not_contains "$RP_OUT" "auth/permission error" "and does not call it auth"
    # One wait only, by design (#1378): no second backoff before giving up,
    # and the retry's own rate-limit error is quoted.
    assert_equals "1" "$(command grep -c '^sleep' "$d/calls.log")" \
        "a rate limit on both creates waits exactly once"
    assert_contains "$RP_OUT" "retry error: HTTP 403: You have exceeded a secondary rate limit." \
        "and quotes the retry's rate-limit error"

    # The accepted trade-off of the broad "try again" arm: an auth error that
    # says it is retried after the wait, but still fails loud - delayed, never
    # missed.
    d="$WORKDIR/gh-auth-tryagain"
    gh_stub "$d" none msg
    printf '%s\n' "HTTP 401: Bad credentials, try again" >"$d/err"
    report "$d"
    assert_equals "2" "$RP_RC" "an auth error saying 'try again' still exits 2"
    assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
        "after one redundant retry"
    assert_equals "1" "$(command grep -c '^sleep' "$d/calls.log")" "and one wait"
    assert_contains "$RP_OUT" "failed twice (with and without labels)" \
        "and the final error says both attempts failed"
}

test_report_fails_loud_when_gh_fails() {
    local d
    for mode in "fail ok" "junk ok" "none fail" "none fail500" "7 fail"; do
        d="$WORKDIR/gh-${mode// /-}"
        # shellcheck disable=SC2086  # two words on purpose
        gh_stub "$d" $mode
        report "$d"
        assert_equals "2" "$RP_RC" "gh failure ($mode) exits 2, never a silent 'reported'"
        if [ "$mode" = "fail ok" ]; then
            assert_contains "$RP_OUT" "gh issue list failed (exit 1): HTTP 502" "a failed lookup quotes gh's stderr"
        fi
        if [ "$mode" = "none fail500" ]; then
            assert_equals "2" "$(command grep -c '^issue create' "$d/calls.log")" \
                "a non-auth rejected create is retried unlabelled once before failing loud"
        fi
    done
    d="$WORKDIR/gh-usage"
    gh_stub "$d" none ok
    RP_RC=0
    PATH="$d:$PATH" "$REAL_BASH" "$REGRESSION" report --run-url https://run/1 --failed "" >/dev/null 2>&1 || RP_RC=$?
    assert_equals "1" "$RP_RC" "an empty --failed is a usage error, not an issue naming nothing"
}

# The workflow must dispatch every tiered gate through `run`, and file through
# `report` — otherwise the schedule runs nothing, or goes red silently.
test_workflow_wires_every_tiered_gate() {
    local wf="$REPO_ROOT/.github/workflows/regression-tier.yml" g
    assert_file_exists "$wf" "the weekly workflow exists"
    for g in lint-shell-portability.sh validate-prescan-differential.sh validate-lint-gates.sh; do
        assert_file_contains "$wf" "bin/regression-tier.sh run tests/$g" "the weekly tier runs $g"
        assert_file_contains "$SCRIPT_DIR/$g" '. "$SCRIPT_DIR/lib/tier.sh"' "$g sources the tier helper"
    done
    assert_file_contains "$wf" "bin/regression-tier.sh report" "a red run files the tracking issue"
    assert_file_contains "$wf" "issues: write" "the report job can write issues"
    assert_file_contains "$wf" "workflow_dispatch:" "it can be dispatched from a branch"
    assert_file_contains "$wf" "cron:" "it is scheduled"
}

run_test test_resolution_table "tier resolution: default full, narrowed smoke, force-full wins, fail open"
run_test test_unknown_tier_fails_loud "an unknown LIBRARIAN_TEST_TIER fails loud (exit 2)"
run_test test_escalation_on_a_changed_subject "a changed subject escalates smoke to full"
run_test test_smoke_corpus_is_changed_plus_canaries "smoke corpus = changed + canaries; a missing canary is recorded"
run_test test_portability_smoke_fires_on_a_changed_file "AC2: smoke portability fires on a defect in a changed file, and only there"
run_test test_differential_smoke_fires_on_a_changed_file "AC2: smoke differential fires on a divergence in a changed file, and only there"
run_test test_lint_gates_escalate_on_a_changed_subject "AC2: a change to a lint-gates subject escalates it to full"
run_test test_differential_escalates_on_a_changed_fragment "a changed differential fragment escalates it to full (#1824)"
run_test test_portability_escalates_on_a_changed_fragment "a changed portability fragment escalates it to full (#1864)"
run_test test_run_accepts_only_a_full_clean_sweep "regression-tier run: green only for a FULL sweep with nothing skipped"
run_test test_run_forces_full_and_clears_inherited_scope "regression-tier run: forces full, clears inherited scope"
run_test test_report_opens_then_comments "regression-tier report: opens the tracking issue, then comments on it"
run_test test_report_files_without_a_temp_file "regression-tier report: files without a temp file for gh's stderr"
run_test test_report_falls_back_when_labels_are_rejected "regression-tier report: rejected labels still open the issue, unlabelled"
run_test test_report_rechecks_before_retrying "regression-tier report: a create that landed despite failing is commented on, not duplicated"
run_test test_report_does_not_retry_an_auth_failure "regression-tier report: an auth failure is not retried and does not blame the labels"
run_test test_report_fails_loud_when_gh_fails "regression-tier report: fails loud on any gh failure"
run_test test_workflow_wires_every_tiered_gate "the weekly workflow runs every tiered gate and files on red"

generate_report
