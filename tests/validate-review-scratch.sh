#!/usr/bin/env bash
# review-scratch.sh — per-run review scratch directory (issue #1094).
#
# Every solo golem used to share $HOME/.cache/librarian-review/solo/, never
# cleared, so one issue's cycle JSON fed another issue's convergence decision.
# Each acceptance criterion maps to a case below, and each case is built on an
# input where the OLD derivation gives the wrong answer — asserting a fresh dir
# on a fixture that was already empty would pass with and without the fix.
#
#   AC1 different issues never share  -> test_solo_runs_on_different_issues_are_isolated
#   AC2 cycle 1 never sees stale files -> test_init_removes_an_earlier_runs_files
#   AC3 one derivation at every site   -> test_every_recipe_site_uses_the_helper
#       (+ #1107: each loop's init is cycle-1-only and paired with path)
#
# #1157 ties a dir to one run: init stamps the issue + a fresh run nonce, and
# path refuses a dir whose stamp is absent, foreign or malformed.
#   init stamps / path echoes the run  -> test_init_stamps_a_run_that_path_echoes
#   path refuses an unowned dir        -> test_path_refuses_a_dir_it_cannot_vouch_for
#
# #1166 adds `remove`, the teardown verb worktree-rm.sh calls.
#   remove deletes golem-N + solo-N    -> test_remove_deletes_both_ids_for_the_issue
#   remove refuses a link / non-dir    -> test_remove_refuses_a_dir_it_does_not_own
#   remove follows a linked ROOT       -> test_remove_accepts_a_symlinked_scratch_root
#   remove refuses a foreign owner     -> test_remove_refuses_a_foreign_owned_dir (needs root/sudo, else SKIP)
#   remove reports a failed rm         -> test_remove_reports_an_rm_it_could_not_finish
#
# #1472 nests each dir under a per-repo key, so two repos' issue N never share.
#   two repos, one issue               -> test_two_repos_never_share_an_issue
#   a worktree and its main checkout   -> test_a_worktree_and_its_main_checkout_agree
#   convergence from the keyed dir     -> test_convergence_reads_both_cycles_from_the_keyed_dir
#   legacy owned / foreign / unknown   -> test_remove_takes_a_legacy_dir_only_on_proof
#   legacy dir of a clone, bad ids     -> test_remove_spares_a_clones_legacy_dir
#   legacy dir with submodule entries  -> test_remove_ignores_submodule_entries_in_a_legacy_diff
#   legacy dir, env / no repo / partial -> test_legacy_ownership_reads_only_the_named_repo
#   no repo / linked key dir           -> test_an_unusable_repo_key_fails_loud
#   --root keys as that cwd would      -> test_root_keys_like_the_cwd
#   a bare repo keys by itself         -> test_a_bare_repo_keys_by_itself
#   --root in a submodule's git dir    -> test_a_submodule_git_dir_proves_no_legacy_dir
#
# Every run uses a sandboxed HOME; the real cache is never touched.
#
# Pure bash + coreutils via `command`. bash-3.2 clean, BSD-regex clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
RS="$REPO_ROOT/plugins/workflow/scripts/review-scratch.sh"
SHIP="$REPO_ROOT/plugins/workflow/skills/ship-issue"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "review-scratch.sh per-run scratch dir (#1094)"

SANDBOX="$(command mktemp -d)"
SANDBOX="$(cd "$SANDBOX" && command pwd -P)"
trap 'command rm -rf "$SANDBOX"' EXIT

# Two repos sharing a HOME. `rs` runs in REPO_A unless a case sets RS_CWD. git's
# hook-exported env is scrubbed, or a pre-push run would resolve the OUTER repo.
GIT_SCRUB=(GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
g() {
    command env "${GIT_SCRUB[@]/#/-u}" git -c user.name=T -c user.email=t@example.com \
        -c commit.gpgsign=false "$@"
}
# mk_repo <dir> <content>: one seed commit, then one commit changing f.txt.
mk_repo() {
    command mkdir -p "$1"
    g -C "${1:?}" init -q
    command printf 'seed %s\n' "$2" >"$1/f.txt"
    g -C "${1:?}" add f.txt
    g -C "${1:?}" commit -qm seed
    command printf 'changed %s\n' "$2" >"$1/f.txt"
    g -C "${1:?}" commit -qam change
}
REPO_A="$SANDBOX/a/proj"
REPO_B="$SANDBOX/b/proj"
mk_repo "$REPO_A" alpha
mk_repo "$REPO_B" beta
RS_CWD="$REPO_A"

# key_of <root>: the repo key, from the constructor the tmux session name uses.
key_of() {
    # shellcheck source=plugins/workflow/scripts/config.sh
    (. "$REPO_ROOT/plugins/workflow/scripts/config.sh" && golem_repo_id "$1")
}
LEGACY="$SANDBOX/home/.cache/librarian-review"
BASE_A="$LEGACY/$(key_of "$REPO_A")"
BASE_B="$LEGACY/$(key_of "$REPO_B")"

# val <key> <output> — echo the value of a `key=value` line.
val() {
    command printf '%s\n' "$2" | command grep "^$1=" | command sed "s/^$1=//"
}

# rs [ENV=...] <args> — run the helper in $RS_CWD with a sandboxed HOME and GOLEM_ID
# scrubbed unless the caller sets it. Prints combined output; status in $RC.
rs() {
    RC=0
    OUT="$(cd "$RS_CWD" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID HOME="$SANDBOX/home" "$@" 2>&1)" || RC=$?
}

test_solo_runs_on_different_issues_are_isolated() {
    rs bash "$RS" init --issue 1094
    assert_exit 0 "$RC" "solo init succeeds"
    local a b
    a="$(val dir "$OUT")"
    assert_equals "solo-1094" "$(val gid "$OUT")" "solo gid is scoped by issue"
    assert_equals "$BASE_A/solo-1094" "$a" \
        "dir sits under \$HOME/.cache/librarian-review/<repo-key>"
    assert_true "[ -d '$a' ]" "init creates the directory"

    rs bash "$RS" init --issue 1095
    b="$(val dir "$OUT")"
    assert_not_empty "$b" "second issue yields a dir"
    if [ "$a" = "$b" ]; then
        _fail "two solo issues share one scratch dir" "Dir: $a"
    fi
}

test_golem_id_wins_over_the_issue() {
    rs GOLEM_ID=golem-7 bash "$RS" init --issue 1094
    assert_exit 0 "$RC" "orchestrated init succeeds"
    assert_equals "golem-7" "$(val gid "$OUT")" "GOLEM_ID is the gid when set"
    assert_equals "$BASE_A/golem-7" "$(val dir "$OUT")" \
        "orchestrated dir is keyed by GOLEM_ID"

    rs GOLEM_ID= bash "$RS" init --issue 12
    assert_equals "solo-12" "$(val gid "$OUT")" "an empty GOLEM_ID reads as unset"
}

test_init_removes_an_earlier_runs_files() {
    rs bash "$RS" init --issue 77
    local d
    d="$(val dir "$OUT")"
    command printf '{"stale":true}\n' >"$d/cycle1.json"

    rs bash "$RS" path --issue 77
    assert_true "[ -f '$d/cycle1.json' ]" "path keeps the run's own files between cycles"

    rs bash "$RS" init --issue 77
    assert_exit 0 "$RC" "init succeeds"
    assert_equals "$d" "$(val dir "$OUT")" "init and path agree on the dir"
    assert_true "[ -d '$d' ]" "init leaves the directory in place"
    assert_true "[ ! -e '$d/cycle1.json' ]" "init removes an earlier run's cycle JSON"
}

test_init_on_a_symlinked_dir_removes_only_the_link() {
    local target="$SANDBOX/outside" base="$BASE_A"
    command mkdir -p "$target" "$base"
    command printf 'keep\n' >"$target/sentinel"
    command ln -s "$target" "$base/solo-88"

    rs bash "$RS" init --issue 88
    assert_exit 0 "$RC" "init over a symlink succeeds"
    assert_true "[ -f '$target/sentinel' ]" "init never deletes through a symlink"
    assert_true "[ -d '$base/solo-88' ] && [ ! -L '$base/solo-88' ]" \
        "init replaces the link with a real directory"
}

test_unsafe_inputs_fail_loud() {
    local base="$BASE_A"
    command mkdir -p "$base/keep"
    command printf 'keep\n' >"$base/keep/sentinel"

    rs bash "$RS" init
    assert_exit 2 "$RC" "missing --issue is refused"
    rs bash "$RS" init --issue abc
    assert_exit 2 "$RC" "non-numeric --issue is refused"
    rs bash "$RS" init --issue ""
    assert_exit 2 "$RC" "empty --issue is refused"
    rs bash "$RS" init --issue 0
    assert_exit 2 "$RC" "--issue 0 is refused"
    rs bash "$RS" init --issue 007
    assert_exit 2 "$RC" "a leading-zero --issue is refused (the stamp is compared as a string)"
    rs GOLEM_ID=.. bash "$RS" init --issue 1
    assert_exit 2 "$RC" "GOLEM_ID=.. is refused"
    rs GOLEM_ID=../keep bash "$RS" init --issue 1
    assert_exit 2 "$RC" "GOLEM_ID with a separator is refused"
    rs GOLEM_ID=. bash "$RS" init --issue 1
    assert_exit 2 "$RC" "GOLEM_ID=. is refused"
    assert_true "[ -f '$base/keep/sentinel' ]" "no refused init deleted anything"

    RC=0
    OUT="$(cd "$RS_CWD" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID HOME= bash "$RS" path --issue 1 2>&1)" || RC=$?
    assert_exit 2 "$RC" "empty HOME is refused"
    RC=0
    OUT="$(cd "$RS_CWD" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID HOME=relative bash "$RS" path --issue 1 2>&1)" || RC=$?
    assert_exit 2 "$RC" "relative HOME is refused"

    rs bash "$RS" wipe --issue 1
    assert_exit 2 "$RC" "unknown subcommand is refused"
    rs bash "$RS" path --issue 1 --bogus
    assert_exit 2 "$RC" "unknown flag is refused"
}

# stamp_of <dir> — the stamp file init writes; one spelling for every case.
stamp_of() {
    command printf '%s/.scratch-stamp' "$1"
}

test_init_stamps_a_run_that_path_echoes() {
    local d r1 r2
    rs bash "$RS" init --issue 1157
    assert_exit 0 "$RC" "init succeeds"
    d="$(val dir "$OUT")"
    r1="$(val run "$OUT")"
    assert_true "printf '%s' '$r1' | grep -E '^[0-9a-f]{16}\$' >/dev/null" \
        "init mints a 16-hex run nonce (got '$r1')"
    assert_equals "issue=1157" "$(command grep '^issue=' "$(stamp_of "$d")")" \
        "the stamp names the issue"
    assert_equals "run=$r1" "$(command grep '^run=' "$(stamp_of "$d")")" \
        "the stamp holds the nonce init printed"

    rs bash "$RS" path --issue 1157
    assert_exit 0 "$RC" "path on this issue's dir succeeds"
    assert_equals "$r1" "$(val run "$OUT")" "path echoes the stamped run, not a new one"
    assert_equals "$d" "$(val dir "$OUT")" "path and init agree on the dir"

    # A second init is a new run: a re-run of the same issue must not reuse the
    # nonce, or its result files would pass as this run's (#1157 gap 1).
    rs bash "$RS" init --issue 1157
    r2="$(val run "$OUT")"
    assert_not_empty "$r2" "the second init mints a run"
    if [ "$r1" = "$r2" ]; then
        _fail "two inits minted the same run nonce" "Run: $r1"
    fi
}

test_path_refuses_a_dir_it_cannot_vouch_for() {
    local base="$BASE_A" d
    # No dir at all: path used to CREATE it, silently starting a fresh run with
    # no --prev-result history.
    rs bash "$RS" path --issue 501
    assert_exit 2 "$RC" "path with no dir is refused"
    assert_contains "$OUT" "no scratch dir for this run" "the refusal names the missing dir"
    assert_contains "$OUT" "init --issue 501" "the refusal says to run init"
    assert_true "[ ! -e '$base/solo-501' ]" "a refused path creates nothing"

    # An unstamped dir — what every pre-#1157 run left behind.
    command mkdir -p "$base/solo-502"
    rs bash "$RS" path --issue 502
    assert_exit 2 "$RC" "path on an unstamped dir is refused"
    assert_contains "$OUT" "no readable run stamp" "the refusal names the missing stamp"

    # A stamp for another issue: one GOLEM_ID reused across two issues.
    rs GOLEM_ID=golem-9 bash "$RS" init --issue 503
    rs GOLEM_ID=golem-9 bash "$RS" path --issue 504
    assert_exit 2 "$RC" "path on another issue's dir is refused"
    assert_contains "$OUT" "stamped for issue 503, not --issue 504" "the refusal names both issues"
    rs GOLEM_ID=golem-9 bash "$RS" path --issue 503
    assert_exit 0 "$RC" "control: the same dir under its own issue is accepted"

    # Malformed stamps: each key missing or garbled in turn.
    d="$base/solo-505"
    command mkdir -p "$d"
    command printf 'run=0123456789abcdef\n' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_exit 2 "$RC" "a stamp with no issue is refused"
    assert_contains "$OUT" "malformed run stamp (issue=''" "a missing issue reads as malformed, not as a mismatch"
    command printf 'issue=505\n' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_exit 2 "$RC" "a stamp with no run is refused"
    command printf 'issue=505\nrun=../x\n' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_exit 2 "$RC" "a stamp with an unsafe run is refused"
    assert_contains "$OUT" "malformed run stamp" "the refusal names the malformed stamp"
    # Shapes init never writes: each must fail HERE, as malformed, not later as
    # a misleading harness null-run or another-issue mismatch.
    command printf 'issue=505\nrun=0123456789abcdef0\n' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_contains "$OUT" "malformed run stamp (run=" "a 17-char run is malformed"
    command printf 'issue=505\nrun=0123456789abcdeg\n' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_contains "$OUT" "malformed run stamp (run=" "a non-hex run is malformed"
    command printf 'issue=0505\nrun=0123456789abcdef\n' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_contains "$OUT" "malformed run stamp (issue=" "a leading-zero stamp issue is malformed, not a mismatch"
    # No trailing newline: the last line must still be read.
    command printf 'issue=505\nrun=0123456789abcdef' >"$(stamp_of "$d")"
    rs bash "$RS" path --issue 505
    assert_exit 0 "$RC" "a stamp without a trailing newline is still read"
    assert_equals "0123456789abcdef" "$(val run "$OUT")" "its run is echoed"

    # A symlinked dir is not this run's dir, even when its target carries a
    # VALID stamp for this very issue — the link itself was never made by init.
    command mkdir -p "$SANDBOX/planted"
    command printf 'issue=507\nrun=0123456789abcdef\n' >"$(stamp_of "$SANDBOX/planted")"
    command ln -s "$SANDBOX/planted" "$base/solo-507"
    rs bash "$RS" path --issue 507
    assert_exit 2 "$RC" "path through a symlinked dir is refused"
    assert_contains "$OUT" "no scratch dir for this run" "the symlink is refused as not-a-dir"
}

test_init_without_a_nonce_keeps_the_old_run() {
    # An `od` that yields no usable bytes: init must fail loud AND, because the
    # nonce is minted before the wipe, leave the existing run untouched.
    local d stub="$SANDBOX/stub-od"
    rs bash "$RS" init --issue 601
    d="$(val dir "$OUT")"
    command printf '{"kept":true}\n' >"$d/attempt1.json"
    command mkdir -p "$stub"
    command printf '#!/usr/bin/env bash\nexit 1\n' >"$stub/od"
    command chmod +x "$stub/od"
    # BASH_ENV scrubbed so no profile can put the real od back ahead of the stub.
    rs BASH_ENV= PATH="$stub:$PATH" bash "$RS" init --issue 601
    assert_exit 2 "$RC" "init with no RNG output is refused"
    assert_contains "$OUT" "could not mint a run nonce" "the refusal names the nonce"
    assert_true "[ -f '$d/attempt1.json' ]" "a failed mint deletes nothing (mint precedes the wipe)"
    assert_true "[ -f '$(stamp_of "$d")' ]" "the old run's stamp survives"
}

# fenced_bash <file> — print only the lines inside ```bash fences: the recipe
# an agent executes, so a prose mention of the helper cannot satisfy AC3.
fenced_bash() {
    command awk '/^```bash/ { f = 1; next } /^```/ { f = 0 } f' "$1"
}

# A recipe line STARTS with the call: anchoring on a leading newline keeps a
# commented-out `# <skill-base-dir>/…` line from satisfying the assertion.
NL='
'
CALL='<skill-base-dir>/../../scripts/review-scratch.sh'

# init_path_shape <file> <unit> — inside ```bash fences, count `init` recipe
# lines, how many carry the `# <unit> 1 only` marker, and how many are followed
# by a `path` recipe line BEFORE their fence closes. Prints
# `init=N marked=N paired=N`. Column-1 anchoring, as with NL above, keeps a
# commented-out call from counting.
init_path_shape() {
    command awk -v call="$CALL" -v unit="$2" '
        /^```bash/ { f = 1; seen = 0; next }
        /^```/     { f = 0; seen = 0; next }
        !f { next }
        index($0, call " init --issue {N}") == 1 {
            n++; seen = 1
            if (index($0, "# " unit " 1 only")) marked++
            next
        }
        seen && index($0, call " path --issue {N}") == 1 { paired++; seen = 0 }
        END { printf "init=%d marked=%d paired=%d\n", n, marked, paired }
    ' "$1"
}

# AC3: the three recipe sites that used to spell the derivation inline must all
# call the helper from a fenced recipe, worktree-safely, and none may keep the
# old shared fallback.
test_every_recipe_site_uses_the_helper() {
    local f body
    for f in adversarial-review-step.md ci-review-protocol.md review-routing.md; do
        body="$NL$(fenced_bash "$SHIP/$f")"
        assert_contains "$body" "$NL$CALL path --issue {N}" \
            "$f has a fenced review-scratch.sh path recipe"
        assert_not_contains "$body" 'GOLEM_ID or "solo"' \
            "$f no longer carries the shared solo fallback"
        # #815: the helper must be run bare and READ, never captured.
        if command printf '%s\n' "$body" | command grep 'review-scratch' |
            command grep -E '\$\(|CLAUDE_PLUGIN_ROOT' >/dev/null; then
            _fail "$f captures review-scratch.sh in a worktree-unsafe spelling"
        fi
    done
    # Both review LOOPS must show the cycle-1 wipe AND the later-cycle keep as
    # alternatives (#1107): exactly one `init`, marked first-iteration-only, with
    # `path` beside it in the SAME fence. An unmarked init, or a path moved to
    # another fence, reads as "always run init" — and on cycle 2 init deletes
    # the cycle JSON review-convergence.sh reads as --prev-result.
    local pair unit
    for pair in adversarial-review-step.md:cycle ci-review-protocol.md:attempt; do
        f="${pair%%:*}" unit="${pair#*:}"
        assert_equals "init=1 marked=1 paired=1" "$(init_path_shape "$SHIP/$f" "$unit")" \
            "$f: one fenced init, '# $unit 1 only', path in the same fence"
    done
}

# #1166: remove deletes BOTH ids the issue can have run under, whatever GOLEM_ID
# the caller carries (teardown runs from the main checkout, where it is unset or
# names another golem), and leaves a sibling issue's dirs alone.
test_remove_deletes_both_ids_for_the_issue() {
    local base="$BASE_A" g
    for g in golem-31 solo-31 golem-32 solo-32; do
        command mkdir -p "$base/$g"
        command printf 'x\n' >"$base/$g/cycle1.json"
    done
    rs GOLEM_ID=golem-32 bash "$RS" remove --issue 31
    assert_exit 0 "$RC" "remove succeeds"
    assert_contains "$OUT" "removed=$base/golem-31" "remove reports golem-31"
    assert_contains "$OUT" "removed=$base/solo-31" "remove reports solo-31"
    assert_true "[ ! -e '$base/golem-31' ]" "golem-31 is gone"
    assert_true "[ ! -e '$base/solo-31' ]" "solo-31 is gone"
    assert_true "[ -f '$base/golem-32/cycle1.json' ]" "GOLEM_ID never redirects remove"
    assert_true "[ -f '$base/solo-32/cycle1.json' ]" "a sibling issue's solo dir survives"

    rs bash "$RS" remove --issue 31
    assert_exit 0 "$RC" "remove of absent dirs is a clean no-op"
    assert_equals "" "$OUT" "an absent dir prints nothing"

    rs bash "$RS" remove --issue 031
    assert_exit 2 "$RC" "remove keeps the canonical issue gate"

    RC=0
    OUT="$(cd "$RS_CWD" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID -uHOME bash "$RS" remove --issue 32 2>&1)" || RC=$?
    assert_exit 2 "$RC" "remove refuses an unset HOME"
    assert_true "[ -f '$base/golem-32/cycle1.json' ]" "an unset-HOME remove deletes nothing"
}

# #1166: a link at the leaf (live or dangling) or a non-directory is refused
# with a WARNING and exit 1 — and the target is untouched. The other id is
# still processed.
test_remove_refuses_a_dir_it_does_not_own() {
    local base="$BASE_A" target="$SANDBOX/victim"
    command mkdir -p "$base/solo-41" "$target"
    command printf 'keep\n' >"$target/sentinel"
    command ln -s "$target" "$base/golem-41"
    rs bash "$RS" remove --issue 41
    assert_exit 1 "$RC" "a refused dir makes remove exit 1"
    assert_contains "$OUT" "WARNING: refusing to remove $base/golem-41" "the refusal names the dir"
    assert_true "[ -f '$target/sentinel' ]" "remove never deletes through a symlink"
    assert_true "[ -L '$base/golem-41' ]" "the refused link is left in place"
    assert_true "[ ! -e '$base/solo-41' ]" "the other id is still removed"

    # A dangling link is refused too, not mistaken for absent.
    command ln -s "$SANDBOX/nowhere" "$base/solo-42"
    rs bash "$RS" remove --issue 42
    assert_exit 1 "$RC" "a dangling link is refused, not skipped"
    assert_true "[ -L '$base/solo-42' ]" "the dangling link is left in place"

    # A regular file where the dir should be is refused, not rm'd.
    command printf 'x\n' >"$base/solo-43"
    rs bash "$RS" remove --issue 43
    assert_exit 1 "$RC" "a non-directory is refused"
    assert_true "[ -f '$base/solo-43' ]" "the file is left in place"
}

# #1166: the scratch ROOT itself may be a symlink (an operator pointing
# ~/.cache at a bigger disk) — the same rule cache_entry_path applies. A real
# directory under a linked root is ours and is removed; a mutant that refused
# every path under a linked root, or compared the un-canonicalized root, fails.
test_remove_accepts_a_symlinked_scratch_root() {
    local home="$SANDBOX/home-linked" real="$SANDBOX/real-cache" key="${BASE_A##*/}"
    command mkdir -p "$home/.cache" "$real/$key/golem-51"
    command printf 'x\n' >"$real/$key/golem-51/cycle1.json"
    command ln -s "$real" "$home/.cache/librarian-review"
    RC=0
    OUT="$(cd "$RS_CWD" && command env "${GIT_SCRUB[@]/#/-u}" -uGOLEM_ID HOME="$home" bash "$RS" remove --issue 51 2>&1)" || RC=$?
    assert_exit 0 "$RC" "remove under a linked root succeeds"
    assert_contains "$OUT" "removed=$home/.cache/librarian-review/$key/golem-51" "the dir is reported removed"
    assert_true "[ ! -e '$real/$key/golem-51' ]" "the dir under the linked root is gone"
    assert_true "[ -d '$real' ]" "the linked root itself survives"
}

# #1166: a dir another uid owns on a shared HOME is refused. Building that
# fixture needs root or passwordless sudo; without either the case SKIPS rather
# than passing (the 27-cache-entry.sh _make_foreign rule).
test_remove_refuses_a_foreign_owned_dir() {
    local base="$BASE_A" d
    d="$base/golem-52"
    command mkdir -p "$d"
    command chmod 0777 "$d"
    if [ "$(command id -u)" = 0 ]; then
        command chown 65534 "$d" 2>/dev/null || true
    else
        command sudo -n chown 65534 "$d" 2>/dev/null || true
    fi
    if [ -O "$d" ]; then
        skip_test "cannot create a foreign-owned fixture (not root, no passwordless sudo)"
        return 0
    fi
    rs bash "$RS" remove --issue 52
    assert_exit 1 "$RC" "a foreign-owned dir makes remove exit 1"
    assert_contains "$OUT" "not owned by the current user" "the ownership refusal is named"
    assert_true "[ -d '$d' ]" "the foreign-owned dir is left in place"
}

# #1166: an rm that cannot finish is reported, never read as a removal: a
# subdirectory without write permission keeps its entry, so `rm -rf` fails and
# the dir remains. remove must warn `could not remove`, exit 1, and print no
# `removed=` line. Root ignores the mode bits, so the case SKIPS there.
test_remove_reports_an_rm_it_could_not_finish() {
    local base="$BASE_A" d
    d="$base/golem-61"
    command mkdir -p "$d/locked"
    command printf 'x\n' >"$d/locked/pinned"
    command chmod 0555 "$d/locked"
    if [ "$(command id -u)" = 0 ]; then
        command chmod 0755 "$d/locked"
        skip_test "root ignores directory write permission; cannot make rm fail"
        return 0
    fi
    rs bash "$RS" remove --issue 61
    command chmod 0755 "$d/locked"
    assert_exit 1 "$RC" "an unfinished rm makes remove exit 1"
    assert_contains "$OUT" "WARNING: could not remove $d" "the failure is named"
    assert_not_contains "$OUT" "removed=$d" "an unfinished rm is never reported as removed"
}

# #1472: two repos on one HOME, both on issue 90. Neither the same basename nor
# the same GOLEM_ID may make them share, and repo A's remove spares repo B.
test_two_repos_never_share_an_issue() {
    local a b
    rs GOLEM_ID=golem-90 bash "$RS" init --issue 90
    a="$(val dir "$OUT")"
    RS_CWD="$REPO_B" rs GOLEM_ID=golem-90 bash "$RS" init --issue 90
    b="$(val dir "$OUT")"
    assert_equals "$BASE_A/golem-90" "$a" "repo A's dir carries its session key"
    assert_equals "$BASE_B/golem-90" "$b" "repo B's dir carries its own"
    assert_true "[ '$a' != '$b' ]" "two repos never share an issue's dir"
    assert_true "[ -f '$(stamp_of "$a")' ]" "repo B's init did not wipe repo A's dir"

    rs bash "$RS" remove --issue 90
    assert_exit 0 "$RC" "remove in repo A succeeds"
    assert_true "[ ! -e '$a' ]" "repo A's dir is gone"
    assert_true "[ -f '$(stamp_of "$b")' ]" "repo B's live dir survives"

    # --root names the subject repo whatever the cwd is.
    rs bash "$RS" remove --issue 90 --root "$REPO_B"
    assert_contains "$OUT" "removed=$b" "--root selects repo B from repo A's cwd"
}

# #1472: the writer runs in a linked worktree, the remover in the main checkout.
test_a_worktree_and_its_main_checkout_agree() {
    local d wt="$REPO_A/.worktrees/issue-91"
    g -C "${REPO_A:?}" worktree add -q "$wt" -b w91 2>/dev/null
    command mkdir -p "$wt/sub"
    RS_CWD="$wt/sub" rs bash "$RS" init --issue 91
    d="$(val dir "$OUT")"
    assert_equals "$BASE_A/solo-91" "$d" "a worktree subdirectory keys by the main checkout"
    rs bash "$RS" path --issue 91
    assert_equals "$d" "$(val dir "$OUT")" "the main checkout reads the same dir"
    rs bash "$RS" remove --issue 91 --root "$REPO_A"
    assert_contains "$OUT" "removed=$d" "the main checkout removes it"

    # From a submodule of that worktree, repo_root answers the WORKTREE, not the
    # main checkout. A gitlink in the index is all git needs to see a submodule.
    mk_repo "$wt/sm" sm
    g -C "${wt:?}" add sm 2>/dev/null
    RS_CWD="$wt/sm" rs bash "$RS" init --issue 91
    assert_equals "$BASE_A/solo-91" "$(val dir "$OUT")" \
        "a submodule of a linked worktree keys by the main checkout"
    # The submodule's own .git directory is not a bare repo it holds.
    rs bash "$RS" path --issue 91 --root "$wt/sm"
    assert_equals "$BASE_A/solo-91" "$(val dir "$OUT")" "a --root naming that submodule agrees"
    rs bash "$RS" remove --issue 91 --root "$wt"
    assert_contains "$OUT" "removed=$BASE_A/solo-91" \
        "a --root naming the linked worktree reaches the same dir"
}

# #1472: cycle 2, reading cycle 1's result back through `path`, still sees it as
# history: the same finding is a duplicate, not novel.
test_convergence_reads_both_cycles_from_the_keyed_dir() {
    local rc="$REPO_ROOT/plugins/workflow/scripts/review-convergence.sh" d run n f
    f='{"file":"f.txt","line":1,"category":"correctness","description":"off by one","severity":"high"}'
    rs bash "$RS" init --issue 92
    d="$(val dir "$OUT")"
    run="$(val run "$OUT")"
    for n in 1 2; do
        rs bash "$RS" path --issue 92
        command printf '{"cycle":%s,"issue":92,"run":"%s","blocking":[%s],"deferrable":[]}\n' \
            "$n" "$(val run "$OUT")" "$f" >"$(val dir "$OUT")/cycle$n.json"
    done
    rs bash "$rc" check --cycle 2 --max-cycles 5 --issue 92 --run "$run" \
        --result "$d/cycle2.json" --prev-result "$d/cycle1.json" \
        --delta-lines 10 --full-lines 10
    assert_exit 0 "$RC" "convergence accepts both cycles' provenance"
    assert_contains "$OUT" "novel=0" "cycle 1's finding is history, not novel"
}

# legacy <gid> <repo|-> : an unqualified pre-#1472 dir, with <repo>'s diff in it.
legacy() {
    command mkdir -p "$LEGACY/$1"
    command printf 'x\n' >"$LEGACY/$1/cycle1.json"
    [ "$2" = "-" ] || g -C "${2:?}" diff HEAD~1 HEAD >"$LEGACY/$1/diff.txt"
}

test_remove_takes_a_legacy_dir_only_on_proof() {
    local empty
    legacy golem-93 "$REPO_A"
    legacy solo-93 "$REPO_B"
    rs bash "$RS" remove --issue 93
    assert_exit 1 "$RC" "a legacy dir left in place makes remove exit 1"
    assert_contains "$OUT" "removed=$LEGACY/golem-93" "an owned legacy dir is removed"
    assert_true "[ ! -e '$LEGACY/golem-93' ]" "the owned legacy dir is gone"
    assert_contains "$OUT" "refusing to remove $LEGACY/solo-93: it is a legacy unqualified dir holding another repo's diff" \
        "a foreign legacy dir is reported"
    assert_true "[ -f '$LEGACY/solo-93/cycle1.json' ]" "the foreign legacy dir survives"

    # One foreign blob among our own is still foreign.
    legacy golem-94 "$REPO_A"
    g -C "${REPO_B:?}" diff HEAD~1 HEAD >>"$LEGACY/golem-94/diff.txt"
    legacy solo-94 -
    rs bash "$RS" remove --issue 94
    assert_true "[ -d '$LEGACY/golem-94' ]" "a partly foreign diff proves nothing"
    assert_contains "$OUT" "refusing to remove $LEGACY/solo-94: it is a legacy unqualified dir and nothing in it proves" \
        "a legacy dir with no diff is reported as unknown"
    assert_true "[ -d '$LEGACY/solo-94' ]" "the unknown legacy dir survives"

    # The empty blob exists in every repo; and an indented `index` line is file
    # CONTENT, not a header. Neither is evidence.
    empty="$(g -C "${REPO_A:?}" hash-object -w -t blob /dev/null)"
    legacy golem-95 -
    command printf 'index 0000000..%s\n index %s\n' "$empty" \
        "$(g -C "${REPO_A:?}" rev-parse --short HEAD~1:f.txt)..$(g -C "${REPO_A:?}" rev-parse --short HEAD:f.txt)" \
        >"$LEGACY/golem-95/diff.txt"
    rs bash "$RS" remove --issue 95
    assert_contains "$OUT" "nothing in it proves" "an empty blob or a content line is not proof"
    assert_true "[ -d '$LEGACY/golem-95' ]" "that dir survives"
    # The sha256 empty blob too. This sha1 repo lacks it, so were it not skipped
    # the refusal would name another repo's diff instead.
    legacy golem-96 -
    command printf 'index 0000000..473a0f4\n' >"$LEGACY/golem-96/diff.txt"
    rs bash "$RS" remove --issue 96
    assert_contains "$OUT" "nothing in it proves" "the sha256 empty blob is not proof either"

    # init/path never adopt a legacy dir.
    rs GOLEM_ID=golem-95 bash "$RS" path --issue 95
    assert_exit 2 "$RC" "path does not read a legacy dir"
}

# Two clones share every OLD-side blob, so those alone must never prove ownership.
test_remove_spares_a_clones_legacy_dir() {
    local clone="$SANDBOX/clone" old new id
    g clone -q "$REPO_A" "$clone"
    g -C "${clone:?}" reset -q --hard HEAD~1
    command printf 'divergent\n' >"$clone/f.txt"
    g -C "${clone:?}" commit -qam divergent
    legacy golem-98 "$clone"
    old="$(g -C "${REPO_A:?}" rev-parse --short HEAD~1:f.txt)"
    new="$(g -C "${REPO_A:?}" rev-parse --short HEAD:f.txt)"
    assert_contains "$(command cat "$LEGACY/golem-98/diff.txt")" "index $old.." \
        "the fixture's old-side blob is one repo A has"
    legacy solo-98 -
    command printf 'index %s..0000000\n' "$old" >"$LEGACY/solo-98/diff.txt"
    rs bash "$RS" remove --issue 98
    assert_contains "$OUT" "refusing to remove $LEGACY/golem-98: it is a legacy unqualified dir holding another repo's diff" \
        "a clone's divergent change is foreign"
    assert_true "[ -d '$LEGACY/golem-98' ]" "the clone's legacy dir survives"
    assert_contains "$OUT" "refusing to remove $LEGACY/solo-98: it is a legacy unqualified dir and nothing in it proves" \
        "a deletion-only diff is unknown, not owned"
    assert_true "[ -d '$LEGACY/solo-98' ]" "that dir survives"

    # Beside an owned line: a combined-diff id list, then a too-short id.
    for id in "$old,$old" "$(command printf '%.6s' "$old")"; do
        legacy golem-99 "$REPO_A"
        command printf 'index %s..%s\n' "$id" "$new" >>"$LEGACY/golem-99/diff.txt"
        rs bash "$RS" remove --issue 99
        assert_contains "$OUT" "nothing in it proves" "the id '$id' makes the diff unusable"
        assert_true "[ -d '$LEGACY/golem-99' ]" "the dir survives id '$id'"
    done
    # A linked diff.txt is not this dir's own evidence.
    g -C "${REPO_A:?}" diff HEAD~1 HEAD >"$SANDBOX/owned.diff"
    command rm -f "$LEGACY/golem-99/diff.txt"
    command ln -s "$SANDBOX/owned.diff" "$LEGACY/golem-99/diff.txt"
    rs bash "$RS" remove --issue 99
    assert_contains "$OUT" "nothing in it proves" "a symlinked diff.txt is not proof"
    assert_true "[ -d '$LEGACY/golem-99' ]" "the dir with the linked diff survives"
}

# A submodule entry's ids are the submodule's commits: never evidence either way.
test_remove_ignores_submodule_entries_in_a_legacy_diff() {
    local c1=1111111 c2=2222222 bump add del
    bump="$(command printf 'diff --git a/sub b/sub\nindex %s..%s 160000' "$c1" "$c2")"
    add="$(command printf 'diff --git a/new b/new\nnew file mode 160000\nindex 0000000..%s' "$c1")"
    del="$(command printf 'diff --git a/old b/old\ndeleted file mode 160000\nindex %s..0000000' "$c1")"

    # Before our own blobs, so the skip must also end at the next file.
    legacy golem-100 -
    {
        command printf '%s\n%s\n%s\n' "$bump" "$add" "$del"
        g -C "${REPO_A:?}" diff HEAD~1 HEAD
    } >"$LEGACY/golem-100/diff.txt"
    # The same entries before a foreign diff must not hide it.
    legacy solo-100 -
    {
        command printf '%s\n%s\n%s\n' "$bump" "$add" "$del"
        g -C "${REPO_B:?}" diff HEAD~1 HEAD
    } >"$LEGACY/solo-100/diff.txt"
    rs bash "$RS" remove --issue 100
    assert_contains "$OUT" "removed=$LEGACY/golem-100" "submodule entries do not make our diff foreign"
    assert_contains "$OUT" "refusing to remove $LEGACY/solo-100: it is a legacy unqualified dir holding another repo's diff" \
        "a foreign blob after submodule entries is still foreign"
    assert_true "[ -d '$LEGACY/solo-100' ]" "that dir survives"

    legacy golem-101 -
    command printf '%s\n%s\n%s\n' "$bump" "$add" "$del" >"$LEGACY/golem-101/diff.txt"
    rs bash "$RS" remove --issue 101
    assert_contains "$OUT" "nothing in it proves" "submodule entries alone prove nothing"
    assert_true "[ -d '$LEGACY/golem-101' ]" "the submodule-only dir survives"
}

test_legacy_ownership_reads_only_the_named_repo() {
    # A git hook exports GIT_DIR; honoring it would read B's objects as A's.
    legacy golem-102 "$REPO_B"
    rs GIT_DIR="$REPO_B/.git" bash "$RS" remove --issue 102 --root "$REPO_A"
    assert_contains "$OUT" "refusing to remove $LEGACY/golem-102: it is a legacy unqualified dir holding another repo's diff" \
        "an inherited GIT_DIR does not lend another repo's objects"
    assert_true "[ -d '$LEGACY/golem-102' ]" "the other repo's legacy dir survives"

    legacy golem-103 "$REPO_A"
    command mkdir -p "$SANDBOX/not-a-repo"
    rs bash "$RS" remove --issue 103 --root "$SANDBOX/not-a-repo"
    assert_exit 2 "$RC" "a --root that is no repo is refused"
    assert_contains "$OUT" "cannot resolve the repo from --root" "the refusal names --root"
    assert_true "[ -d '$LEGACY/golem-103' ]" "that legacy dir survives"

    # A partial clone fetches a missing blob when asked for its full id. Its
    # remote holds these; the clone itself must not count as holding them.
    local partial="$SANDBOX/partial" new
    g -C "${REPO_A:?}" config uploadpack.allowFilter true
    g -C "${REPO_A:?}" config uploadpack.allowAnySHA1InWant true
    g clone -q --no-checkout --filter=blob:none "file://$REPO_A" "$partial"
    legacy golem-104 -
    g -C "${REPO_A:?}" diff --full-index HEAD~1 HEAD >"$LEGACY/golem-104/diff.txt"
    rs bash "$RS" remove --issue 104 --root "$partial"
    assert_contains "$OUT" "refusing to remove $LEGACY/golem-104: it is a legacy unqualified dir holding another repo's diff" \
        "blobs only the promisor remote has are not this clone's"
    assert_true "[ -d '$LEGACY/golem-104' ]" "the dir survives a partial clone's teardown"
    # Control: without the guard the same query does fetch the blob.
    new="$(g -C "${REPO_A:?}" rev-parse HEAD:f.txt)"
    assert_true "g -C '${partial:?}' cat-file -e '$new^{blob}'" "the fixture can lazy-fetch"
}

test_an_unusable_repo_key_fails_loud() {
    local out="$SANDBOX/linked-key" v
    RS_CWD="$SANDBOX" rs bash "$RS" init --issue 96
    assert_exit 2 "$RC" "init outside a repo is refused"
    assert_contains "$OUT" "cannot resolve the repo" "the refusal names the cause"
    assert_true "[ ! -e '$LEGACY/solo-96' ]" "no fallback to the shared root"
    rs bash "$RS" init --issue 96 --root relative
    assert_exit 2 "$RC" "a relative --root is refused"
    rs bash "$RS" init --issue 96 --root
    assert_exit 2 "$RC" "a --root with no value is refused"
    assert_contains "$OUT" "--root requires a value" "the refusal names the flag"
    rs bash "$RS" init --issue 96 --root "$SANDBOX/missing"
    assert_exit 2 "$RC" "a nonexistent --root is refused"
    assert_contains "$OUT" "--root must be an existing directory" "the refusal says why"
    # A pruned worktree: its .git file names a gitdir that is gone.
    command mkdir -p "$SANDBOX/pruned"
    command printf 'gitdir: /nonexistent\n' >"$SANDBOX/pruned/.git"
    rs bash "$RS" init --issue 96 --root "$SANDBOX/pruned"
    assert_exit 2 "$RC" "a --root with a dead .git file is refused"
    assert_contains "$OUT" "cannot resolve the repo from --root '$SANDBOX/pruned'" "the refusal names it"
    # A pre-2.31 git echoes --path-format back; that is not "not a repo" (#1551).
    command mkdir -p "$SANDBOX/oldgit" "$REPO_A/deep"
    command printf '#!/usr/bin/env sh\nprintf "%%s\\n" --path-format=absolute .git\n' >"$SANDBOX/oldgit/git"
    command chmod +x "$SANDBOX/oldgit/git"
    rs BASH_ENV= PATH="$SANDBOX/oldgit:$PATH" bash "$RS" init --issue 96 --root "$REPO_A/deep"
    assert_exit 2 "$RC" "a --root an old git cannot resolve is refused"
    assert_contains "$OUT" "cannot resolve the repo from --root '$REPO_A/deep'" "the refusal names the --root"
    assert_contains "$OUT" "2.31" "it says the git is too old"
    assert_equals "" "$(command find "$LEGACY" -name solo-96)" "no refusal created a scratch dir"

    # A symlinked <repo-key> dir: the leaf is real, but it lives elsewhere.
    mk_repo "$SANDBOX/c" gamma
    command mkdir -p "$out/solo-97"
    command printf 'keep\n' >"$out/solo-97/sentinel"
    command ln -s "$out" "$LEGACY/$(key_of "$SANDBOX/c")"
    for v in init path; do
        RS_CWD="$SANDBOX/c" rs bash "$RS" "$v" --issue 97
        assert_exit 2 "$RC" "$v through a linked key dir is refused"
        assert_contains "$OUT" "is a symlink" "$v names the link"
    done
    RS_CWD="$SANDBOX/c" rs bash "$RS" remove --issue 97
    assert_exit 1 "$RC" "remove through a linked key dir is refused"
    assert_true "[ -f '$out/solo-97/sentinel' ]" "nothing behind the link is deleted"
}

# Any directory of a checkout, or a link to it, reaches the checkout's key.
test_root_keys_like_the_cwd() {
    command mkdir -p "$REPO_A/deep/er"
    command ln -s "$REPO_A" "$SANDBOX/link-a"
    rs bash "$RS" init --issue 105 --root "$REPO_A/deep/er"
    assert_equals "$BASE_A/solo-105" "$(val dir "$OUT")" "a subdirectory --root keys like its checkout"
    rs bash "$RS" remove --issue 105 --root "$SANDBOX/link-a/"
    assert_contains "$OUT" "removed=$BASE_A/solo-105" "a symlinked --root reaches the same dir"

    # Any other git failure must not fall back to --root as given. A config git
    # cannot parse stands in for "dubious ownership", which fails the same way.
    local cfg="$SANDBOX/home/.gitconfig"
    command printf '[broken\n' >"$cfg"
    rs bash "$RS" init --issue 105 --root "$REPO_A/deep/er"
    command rm -f "$cfg"
    assert_exit 2 "$RC" "a checkout git refuses to read is refused"
    assert_contains "$OUT" "cannot resolve the repo from --root" "the refusal names --root"
    assert_true "[ ! -e '$LEGACY/$(key_of "$REPO_A/deep/er")' ]" "no dir is keyed by the subdirectory"

    # A .git file naming a bare repo beside it: repo_root answers this very
    # directory, so the climb must stop there. Bounded, since the bug is a hang.
    local hub="$SANDBOX/hub"
    command mkdir -p "$hub"
    g clone -q --bare "$REPO_A" "$hub/.bare"
    command printf 'gitdir: ./.bare\n' >"$hub/.git"
    # shellcheck disable=SC2016  # expanded by the inner bash
    rs bash -c '. "$1" && bounded_run 20 bash "$2" init --issue 105 --root "$3"' _ \
        "$REPO_ROOT/bin/bounded-run.sh" "$RS" "$hub"
    assert_exit 0 "$RC" "a checkout backed by a sibling bare repo resolves"
    assert_equals "$LEGACY/$(key_of "$hub")/solo-105" "$(val dir "$OUT")" "it keys by its own path"
}

# A bare repo is its own root (#1585), so siblings differ, and one inside an
# unrelated outer repo borrows neither that repo's key nor its objects.
test_a_bare_repo_keys_by_itself() {
    local outer="$SANDBOX/outer" srv="$SANDBOX/outer/srv" d cfg="$SANDBOX/home/.gitconfig" live
    mk_repo "$outer" outer
    command mkdir -p "$srv"
    g clone -q --bare "$REPO_A" "$srv/a.git"
    g clone -q --bare "$REPO_A" "$srv/b.git"
    g -C "$srv/a.git" worktree add -q "$srv/wt" -b w106 2>/dev/null
    RS_CWD="$srv/wt" rs bash "$RS" init --issue 106
    d="$(val dir "$OUT")"
    assert_equals "$LEGACY/$(key_of "$srv/a.git")/solo-106" "$d" "a bare repo's worktree keys by the bare repo"
    RS_CWD="$srv/b.git" rs bash "$RS" init --issue 106
    live="$(val dir "$OUT")"
    assert_true "[ '$d' != '$live' ]" "a sibling bare repo gets another dir"
    command ln -s "$srv/a.git" "$SANDBOX/link-a-git"
    rs bash "$RS" path --issue 106 --root "$SANDBOX/link-a-git"
    assert_equals "$d" "$(val dir "$OUT")" "a symlink to the bare repo reaches it too"
    legacy golem-106 "$outer"
    legacy solo-106 "$REPO_A"
    rs bash "$RS" remove --issue 106 --root "$srv/a.git"
    assert_contains "$OUT" "removed=$d" "a --root naming the bare repo reaches the same dir"
    assert_contains "$OUT" "removed=$LEGACY/solo-106" "a legacy dir is proven against the bare repo's objects"
    assert_true "[ -d '$LEGACY/golem-106' ]" "the outer repo's legacy dir survives"
    assert_true "[ -f '$(stamp_of "$live")' ]" "the sibling's live dir survives"

    # A git that refuses bare repos by cwd still serves their worktrees, so
    # `remove` must reach the dir init made there, and never the outer repo's.
    RS_CWD="$outer" rs bash "$RS" init --issue 107
    live="$(val dir "$OUT")"
    legacy golem-107 "$REPO_A"
    command printf '[safe]\n\tbareRepository = explicit\n' >"$cfg"
    rs git -C "$srv/a.git" rev-parse --git-dir
    assert_true "[ '$RC' -ne 0 ]" "the fixture's git refuses the bare repo"
    RS_CWD="$srv/wt" rs bash "$RS" init --issue 107
    d="$(val dir "$OUT")"
    assert_equals "$LEGACY/$(key_of "$srv/a.git")/solo-107" "$d" "its worktree still keys by the bare repo"
    rs bash "$RS" remove --issue 107 --root "$srv/a.git"
    command rm -f "$cfg"
    assert_contains "$OUT" "removed=$d" "a refused bare --root still reaches its own dir"
    assert_exit 1 "$RC" "a legacy dir git cannot vouch for is refused"
    assert_true "[ -d '$LEGACY/golem-107' ]" "that legacy dir survives"
    assert_true "[ -f '$(stamp_of "$live")' ]" "the outer repo's live dir survives"
}

# A submodule's git dir answers super/.git/modules, which is not its own root: git
# there reads the SUPERPROJECT's objects, so they must not prove a legacy dir ours.
test_a_submodule_git_dir_proves_no_legacy_dir() {
    local super="$SANDBOX/super-gd"
    mk_repo "$super" super-gd
    command mkdir -p "$super/.git/modules"
    g clone -q --bare "$REPO_B" "$super/.git/modules/mod"
    legacy golem-108 "$super"
    rs bash "$RS" remove --issue 108 --root "$super/.git/modules/mod"
    assert_exit 1 "$RC" "the legacy dir is left in place"
    assert_contains "$OUT" "refusing to remove $LEGACY/golem-108: it is a legacy unqualified dir and nothing in it proves" \
        "the superproject's objects prove nothing"
    assert_true "[ -d '$LEGACY/golem-108' ]" "the superproject's legacy dir survives"
}

run_test test_solo_runs_on_different_issues_are_isolated
run_test test_golem_id_wins_over_the_issue
run_test test_init_removes_an_earlier_runs_files
run_test test_init_on_a_symlinked_dir_removes_only_the_link
run_test test_unsafe_inputs_fail_loud
run_test test_init_stamps_a_run_that_path_echoes
run_test test_path_refuses_a_dir_it_cannot_vouch_for
run_test test_init_without_a_nonce_keeps_the_old_run
run_test test_every_recipe_site_uses_the_helper
run_test test_remove_deletes_both_ids_for_the_issue
run_test test_remove_refuses_a_dir_it_does_not_own
run_test test_remove_accepts_a_symlinked_scratch_root
run_test test_remove_refuses_a_foreign_owned_dir
run_test test_remove_reports_an_rm_it_could_not_finish
run_test test_two_repos_never_share_an_issue
run_test test_a_worktree_and_its_main_checkout_agree
run_test test_convergence_reads_both_cycles_from_the_keyed_dir
run_test test_remove_takes_a_legacy_dir_only_on_proof
run_test test_remove_spares_a_clones_legacy_dir
run_test test_remove_ignores_submodule_entries_in_a_legacy_diff
run_test test_legacy_ownership_reads_only_the_named_repo
run_test test_an_unusable_repo_key_fails_loud
run_test test_root_keys_like_the_cwd
run_test test_a_bare_repo_keys_by_itself
run_test test_a_submodule_git_dir_proves_no_legacy_dir

generate_report
