# shellcheck shell=bash
# ci-wait.sh head pinning (#1271).
#
# Sourced, not executed: dispatched by tests/validate-ci-wait.sh, which sources
# the shared stubs/helpers (tests/lib/ci-wait-sandbox.sh) first.

# --- 6. Head pinning (#1271) ----------------------------------------------------------
# The race itself: the push landed (B) but GitHub's PR head still names the old
# green commit (A). Unpinned, poll 1 reads A's checks and passes at elapsed 0.
test_stale_head_with_green_checks_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "the old head's green checks never pass the expected head"
    assert_equals "pending" "$(val result "$OUT")" "result=pending, not pass"
    assert_equals "$SHA_A" "$(val head "$OUT")" "head= names the commit actually read"
    assert_contains "$OUT" "not the expected $SHA_B" "the mismatch is named"
    local notes
    notes="$(command printf '%s\n' "$OUT" | command grep -c 'waiting for it to catch up' || true)"
    assert_equals "1" "$notes" "the mismatch note is printed once, not every poll"
    assert_true "[ $(polls) -ge 2 ]" "once-only is measured over several polls"
    # A stale head's RED checks are about another commit too: pending, not fail.
    reset '[]'
    command printf '%s\n' '[{"bucket":"fail"}]' >"$SB/checks.$SHA_A"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "the old head's red checks never fail the expected head"
    assert_equals "pending" "$(val result "$OUT")" "stale red -> result=pending"
}

# The PR catches up to B, whose checks have not registered: A's green checks
# are read on poll 1 (and overridden), then B's ZERO checks stay pending.
test_new_head_with_no_checks_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "0 check runs on the head SHA is pending"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head=B"
}

# The PR head catches up mid-wait: pending while A, pass once B is green.
test_head_catches_up_then_passes() {
    need_jq || return 0
    reset '[]'
    # Two head reads per poll: poll 1 sees A, A; poll 2 onward sees B.
    command printf '%s\n' "$SHA_A" "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_B"
    run_cw 7 --level 3 --expect-head "$SHA_B"
    assert_exit 0 "$RC" "pass once the expected head is green"
    assert_equals "$SHA_B" "$(val head "$OUT")" "the pass is for B"
    assert_equals "2" "$(polls)" "poll 1 (stale head) did not decide"
}

# The head moves between the two bracket reads: the checks state may be
# either commit's, so it is pending — even with no --expect-head.
test_head_moving_mid_read_is_pending() {
    need_jq || return 0
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2
    assert_exit 8 "$RC" "A's green checks read while the head moved to B never pass"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head= is the post-read head"
    # Pinned: the post-read head MATCHES --expect-head, so only the bracket
    # rule stands between A's green checks and a pass for B.
    reset '[]'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    command printf '%s\n' "$GREEN" >"$SB/checks.$SHA_A"
    command printf '[]\n' >"$SB/checks.$SHA_B"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "pinned: a head that moved mid-read never passes"
    assert_equals "pending" "$(val result "$OUT")" "pinned: result=pending"
    assert_equals "$SHA_B" "$(val head "$OUT")" "pinned: head=B"
}

# Every verdict names its head, on both sources and every exit that emits one.
test_every_verdict_names_its_head() {
    need_jq || return 0
    local spec want lvl
    for spec in "0:3:$GREEN" '1:3:[{"bucket":"fail"}]' '8:2:[]' '9:3:[]'; do
        want="${spec%%:*}"
        lvl="${spec#*:}"
        lvl="${lvl%%:*}"
        reset "${spec#*:*:}"
        run_cw 7 --level "$lvl" --expect-head "$SHA_A"
        assert_exit "$want" "$RC" "checks source, exit $want"
        assert_equals "$SHA_A" "$(val head "$OUT")" "checks source, exit $want carries head="
    done
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "actions source passes"
    assert_equals "$SHA_A" "$(val head "$OUT")" "actions source carries head="
    # The fallback honors --expect-head too.
    reset 'PAT403'
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 2 --expect-head "$SHA_B"
    assert_exit 8 "$RC" "actions source: a stale head's green runs never pass"
}

# The PAT switch re-resolves the head: the checks pre-read saw A, the fallback
# reads B, and the verdict is pinned to B — the commit it actually judged.
test_pat_transition_pins_the_fallback_head() {
    need_jq || return 0
    reset 'PAT403'
    command printf '%s\n' "$SHA_A" "$SHA_B" >"$SB/heads"
    runs "$SHA_B" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_B"
    assert_exit 0 "$RC" "B's green runs pass once the fallback reads B"
    assert_equals "$SHA_B" "$(val head "$OUT")" "head= is the fallback's head, not the pre-read's"
    assert_equals "actions" "$(val source "$OUT")" "source=actions"
}

test_expect_head_must_be_a_sha() {
    local bad
    for bad in '' nope "${SHA_A%a}" "${SHA_A}a" "$(command printf '%s' "$SHA_A" | command tr a A)"; do
        reset '[]'
        run_cw 7 --level 3 --expect-head "$bad"
        assert_exit 2 "$RC" "--expect-head '$bad' is a usage error"
        assert_equals "0" "$(polls)" "no poll on a bad --expect-head"
    done
}

# The checks path resolves the head twice per poll; a failure at EITHER read is
# exit 3 with no result — an unpinned state must never stand in for a pinned one.
test_checks_path_head_errors_fail_loud() {
    need_jq || return 0
    local heads
    for heads in 'VIEWERR' 'not-a-sha' "$SHA_A VIEWERR" "$SHA_A not-a-sha"; do
        reset "$GREEN"
        # shellcheck disable=SC2086 # word-split on purpose: one head per line
        command printf '%s\n' $heads >"$SB/heads"
        run_cw 7 --level 3
        assert_exit 3 "$RC" "head read sequence '$heads' on the checks path -> exit 3"
        assert_not_contains "$OUT" "result=" "no result for head sequence '$heads'"
    done
    reset "$GREEN"
    command printf '%s\n' "$SHA_A" "$SHA_A" "VIEWERR" >"$SB/heads"
    # Make poll 1 pending so a poll 2 happens and its first read is the one that fails.
    command printf '[]\n' >"$SB/checks.$SHA_A"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "a head read failing on a LATER poll -> exit 3"
    assert_not_contains "$OUT" "result=" "no result when a later poll's head read fails"
}

# gh >= 2.106 prints `hint:` blocks on stderr, and gh_bounded used to merge
# stderr into every parsed capture. Seen live on PR #1293 (every poll died at
# exit 3); #1418 split the streams. With the stub's hint mode on, EVERY gh call
# hints, so each verdict path below has to read its answer from stdout alone —
# while the two arms that classify gh's stderr on purpose keep firing.
test_gh_hint_on_every_verb() {
    need_jq || return 0
    local spec want
    # Checks path: pass / fail (rc 1 + word) / pending-then-pass.
    for spec in "0:$GREEN" '1:[{"bucket":"fail"}]'; do
        want="${spec%%:*}"
        reset "${spec#*:}"
        : >"$SB/hint"
        run_cw 7 --level 3 --expect-head "$SHA_A"
        assert_exit "$want" "$RC" "hinted checks read -> exit $want"
        assert_equals "$SHA_A" "$(val head "$OUT")" "head= is the SHA, not the hint (exit $want)"
    done
    reset '[{"bucket":"pending"}]' "$GREEN"
    : >"$SB/hint"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "hinted pending then pass -> exit 0"
    assert_equals "2" "$(polls)" "the hinted pending poll was read as pending"
    # stderr-classified arm 1: `no checks reported` (rc 1) is still pending.
    reset 'NOCHECKS' "$GREEN"
    : >"$SB/hint"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "hinted 'no checks reported' is still pending, then passes"
    # ...and still anchored: a different error containing the phrase fails loud.
    reset 'EMBEDDED'
    : >"$SB/hint"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted embedded phrase still fails loud"
    # ...and still rc-gated: the phrase at an exit other than 1 fails loud.
    reset 'NOCHECKS_RC2'
    : >"$SB/hint"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted 'no checks reported' at rc 2 still fails loud"
    # stderr-classified arm 2: the PAT refusal still enters the Actions fallback,
    # and only at rc 1.
    reset 'PAT403_RC2'
    : >"$SB/hint"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted PAT refusal at rc 2 still fails loud"
    assert_equals "0" "$(runs_calls)" "no fallback off a hinted non-1 exit"
    reset 'PAT403'
    : >"$SB/hint"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "hinted PAT refusal -> Actions fallback passes"
    assert_equals "actions" "$(val source "$OUT")" "decided by the fallback"
    assert_equals "$SHA_A" "$(command head -n 1 "$SB/runs.log" | command cut -d' ' -f1)" "runs queried for the bare SHA"
    # ...and still fails closed where the fallback is forbidden.
    reset 'PAT403'
    : >"$SB/hint"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --require-checks-api
    assert_exit 3 "$RC" "hinted PAT refusal + --require-checks-api -> exit 3"
    assert_contains "$OUT" "forbids the Actions fallback" "the refusal is named"
    assert_contains "$OUT" "Resource not accessible" "gh's diagnostic is quoted"
    reset 'PAT403'
    : >"$SB/hint"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z completed success)]"
    run_cw 7 --level 3 --require-check "Merge gate"
    assert_exit 3 "$RC" "hinted PAT refusal + a declared required check -> exit 3 (#1347)"
    assert_contains "$OUT" "cannot be verified — refusing" "it is the #1347 refusal"
    # Rerun cross-check (runs_active): a queued rerun still holds a pass.
    reset "$GREEN"
    : >"$SB/hint"
    runs "$SHA_A" "[$(run_json CI 2026-01-01T00:00:00Z queued)]"
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "hinted cross-check still reads the queued rerun"
    reset "$GREEN"
    : >"$SB/hint"
    runs "$SHA_A" 'RUNERR'
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 3 "$RC" "hinted cross-check failure -> exit 3"
    assert_contains "$OUT" "rerun cross-check" "the cross-check is named"
    assert_contains "$OUT" "Internal Server Error" "gh's diagnostic is quoted past the hint"
    # A real error still quotes gh's own diagnostic past the hint.
    reset 'ERROR'
    : >"$SB/hint"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted gh error -> exit 3"
    assert_contains "$OUT" "bad gateway" "gh's diagnostic is still quoted"
    assert_contains "$OUT" "gh stderr: hint:" "hint mode is live: the hint really reached ci-wait"
    # gh_diag quotes BOTH streams when both carry text: the unreadable stdout
    # and gh's own stderr diagnostic.
    reset 'BOTH'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "junk stdout + stderr diagnostic -> exit 3"
    assert_contains "$OUT" "not-a-word; gh stderr: HTTP 500: upstream exploded" "both streams are quoted"
    # A hinted run-list failure (Actions fallback) still names gh's diagnostic.
    reset 'PAT403'
    : >"$SB/hint"
    runs "$SHA_A" 'RUNERR'
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted run list failure -> exit 3"
    assert_contains "$OUT" "Internal Server Error" "gh's run-list diagnostic is quoted past the hint"
    # resolve_head's failure branches (where #1418 began) quote gh past a hint.
    reset "$GREEN"
    : >"$SB/hint"
    command printf 'VIEWERR\n' >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted pr view failure -> exit 3"
    assert_contains "$OUT" "HTTP 404: Not Found" "gh's pr-view diagnostic is quoted past the hint"
    assert_contains "$OUT" "gh stderr: hint:" "the hint reached ci-wait on pr view"
    reset "$GREEN"
    : >"$SB/hint"
    command printf 'not-a-sha\n' >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "hinted non-SHA head -> exit 3"
    assert_contains "$OUT" "no usable head SHA: not-a-sha" "the unusable answer is quoted"
    # The heads-file HINT: spelling (pr view only) keeps working.
    reset "$GREEN"
    command printf '%s\n' "HINT:$SHA_A" >"$SB/heads"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "a pr-view-only hint still passes"
    # stdout is the whole answer now: two SHA lines cannot be pinned.
    reset "$GREEN"
    command printf '%s\n' "TWO:$SHA_A:$SHA_B" >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "two head SHAs on stdout -> exit 3"
    assert_contains "$OUT" "no usable head SHA" "the unusable answer is named"
    assert_not_contains "$OUT" "result=" "no result on an ambiguous head"
    # Even the SAME SHA twice — which #1271's line picker accepted — fails
    # closed now: stdout must be exactly one SHA.
    reset "$GREEN"
    command printf '%s\n' "TWO:$SHA_A:$SHA_A" >"$SB/heads"
    run_cw 7 --level 3
    assert_exit 3 "$RC" "the same head SHA twice on stdout -> exit 3"
    assert_contains "$OUT" "no usable head SHA" "the duplicated answer is refused"
}

# gh_bounded parks gh's stderr in a temp file; none may outlive the call, on a
# normal answer or on a 124 timeout (#1418). TMPDIR points mktemp at a private
# dir so "nothing left" is checkable.
test_gh_stderr_temp_files_are_removed() {
    need_jq || return 0
    local tdir="$SB/tmpdir"
    command rm -rf "$tdir"
    command mkdir -p "$tdir"
    reset "$GREEN"
    : >"$SB/hint"
    RC=0
    OUT="$(cw_env TMPDIR="$tdir" "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 0 "$RC" "a hinted pass under a private TMPDIR"
    assert_equals "" "$(command ls -A "$tdir")" "no temp file left after a normal run"
    reset 'ERROR'
    : >"$SB/hint"
    RC=0
    OUT="$(cw_env TMPDIR="$tdir" "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a hinted gh failure under a private TMPDIR"
    assert_equals "" "$(command ls -A "$tdir")" "no temp file left after a gh failure"
    reset 'HANG'
    RC=0
    OUT="$(cw_env TMPDIR="$tdir" LIBRARIAN_CI_WAIT_POLL_TIMEOUT=1 "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "a hung gh is still bounded"
    assert_contains "$OUT" "did not answer" "the timeout is named"
    assert_equals "" "$(command ls -A "$tdir")" "no temp file left after a 124"
    # _gh_split EXECs gh so the pid bounded_run kills IS gh: the hung call must
    # be gone, not orphaned behind a killed subshell. No race: bounded_run
    # `wait`s on that pid before returning, which reaps it, so a live pid here
    # is a process that survived the kill.
    if [ -s "$SB/hang.pid" ]; then
        if command kill -0 "$(command cat "$SB/hang.pid")" 2>/dev/null; then
            command kill -KILL "$(command cat "$SB/hang.pid")" 2>/dev/null || :
            assert_equals "killed" "still running" "the timed-out gh is killed, not orphaned"
        else
            assert_equals "killed" "killed" "the timed-out gh is killed, not orphaned"
        fi
    else
        assert_equals "pid recorded" "no pid" "the HANG stub recorded its pid"
    fi
    # No temp file can be made at all: fail loud, naming why — never a pass.
    reset "$GREEN"
    RC=0
    OUT="$(cw_env TMPDIR="$SB/no-such-dir" "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_exit 3 "$RC" "an unusable TMPDIR -> exit 3"
    assert_contains "$OUT" "cannot create a temp dir" "the cause is named"
    assert_contains "$OUT" "gh was not run" "it says gh never ran"
    assert_not_contains "$OUT" "gh stderr:" "the failure is not credited to gh's stderr"
    assert_not_contains "$OUT" "failed (exit" "nor to a gh exit code"
    assert_equals "0" "$(command wc -l <"$SB/view.log" | command tr -d ' ')" "gh pr view was never invoked"
    assert_equals "0" "$(polls)" "gh pr checks was never invoked"
    # gh_bounded's temp dir succeeds but bounded_run's own `mktemp -d` fails:
    # its rc 2 must not be reported as gh's. The mktemp stub fails exactly call
    # #2 — gh_bounded makes #1, bounded_run #2 — and the count is asserted, so
    # a new mktemp call anywhere earlier shows up as a red count, not a pass
    # for the wrong reason.
    local mkbin="$SB/mkbin"
    command mkdir -p "$mkbin"
    command printf '#!/usr/bin/env bash\nn=$(( $(cat "%s/mk.count" 2>/dev/null || echo 0) + 1 ))\necho "$n" >"%s/mk.count"\n[ "$n" -eq 2 ] && exit 1\nexec %s "$@"\n' \
        "$SB" "$SB" "$(command -v mktemp)" >"$mkbin/mktemp"
    command chmod +x "$mkbin/mktemp"
    command rm -f "$SB/mk.count"
    command rm -rf "$tdir"
    command mkdir -p "$tdir"
    reset "$GREEN"
    RC=0
    OUT="$(cw_env TMPDIR="$tdir" PATH="$mkbin:$STUB_BIN:$PATH" "$CW" 7 --level 3 --interval 0 2>&1)" || RC=$?
    assert_equals "2" "$(command cat "$SB/mk.count" 2>/dev/null)" "exactly two mktemp calls: gh_bounded's, then bounded_run's"
    assert_equals "" "$(command ls -A "$tdir")" "gh_bounded's temp dir is removed on this early exit too"
    assert_exit 3 "$RC" "bounded_run's own setup failure -> exit 3"
    assert_contains "$OUT" "gh could not be started" "the real cause is named"
    assert_not_contains "$OUT" "failed (exit" "its rc 2 is not credited to gh"
    assert_equals "0" "$(command wc -l <"$SB/view.log" | command tr -d ' ')" "gh was never invoked"
    assert_not_contains "$OUT" "result=" "no result when gh could not be called"
}

# gh_bounded's no-stderr-file branch, driven directly: the function (and the
# two it calls) are sliced out of ci-wait.sh, bounded_run is replaced by a stub
# that returns a chosen rc WITHOUT starting its subject. A 124 there is the
# watcher firing before _gh_split's redirect: still a timeout, never "gh could
# not be started". Any other rc is the not-started report. The race itself
# cannot be forced end to end; this pins the guard that handles it.
test_gh_bounded_missing_stderr_file_by_rc() {
    local tdir="$SB/tmpdir-slice" body rc out
    body="$(command sed -n -e '/^_gh_split() {/,/^}/p' -e '/^gh_not_run() {/,/^}/p' \
        -e '/^gh_bounded() {/,/^}/p' "$CW")"
    assert_contains "$body" "gh_bounded() {" "gh_bounded was sliced out of ci-wait.sh"
    assert_contains "$body" "gh_not_run() {" "gh_not_run was sliced out of ci-wait.sh"
    for rc in 124 2; do
        command rm -f "$SB/slice.errpath"
        command rm -rf "$tdir"
        command mkdir -p "$tdir"
        out="$(
            {
                export TMPDIR="$tdir" # exported: mktemp reads it from the env
                # shellcheck disable=SC2034 # read by the eval'd gh_bounded
                POLL_TIMEOUT_SECS=1
                eval "$body"
                # shellcheck disable=SC2317 # called by gh_bounded via the eval'd body
                bounded_run() {
                    command printf '%s\n' "$3" >"$SB/slice.errpath" # _gh_split's stderr path
                    return "$STUB_RC"
                }
                STUB_RC="$rc"
                gh_bounded pr view 7 && echo "rc=0" || echo "rc=$?"
            } 2>&1
        )" || :
        if [ "$rc" = 124 ]; then
            assert_contains "$out" "rc=124" "no stderr file + 124 returns the timeout to the caller"
            assert_not_contains "$out" "could not be started" "a pre-redirect timeout is not a not-started report"
        else
            assert_contains "$out" "gh could not be started (exit 2)" "no stderr file + rc 2 is the not-started report"
            assert_not_contains "$out" "rc=2" "it exits rather than handing rc 2 to a caller as gh's"
        fi
        assert_equals "" "$(command ls -A "$tdir")" "the temp dir is removed (rc $rc)"
        case "$(command cat "$SB/slice.errpath" 2>/dev/null)" in
            "$tdir"/*) assert_equals "under" "under" "gh_bounded used the private TMPDIR (rc $rc)" ;;
            *) assert_equals "under $tdir" "$(command cat "$SB/slice.errpath" 2>/dev/null)" "gh_bounded used the private TMPDIR (rc $rc)" ;;
        esac
    done
}

# Operator rule: without --expect-head, warn ONCE that the verdict is unpinned;
# with it, never. Exit codes are identical either way.
test_unpinned_warning_once_without_flag() {
    need_jq || return 0
    local n
    reset '[]' '[]' "$GREEN"
    run_cw 7 --level 3
    assert_exit 0 "$RC" "unpinned run still passes with exit 0"
    n="$(command printf '%s\n' "$OUT" | command grep -c 'not pinned to a pushed SHA' || true)"
    assert_equals "1" "$n" "the unpinned warning appears exactly once over a 3-poll wait"
    reset '[]' '[]' "$GREEN"
    run_cw 7 --level 3 --expect-head "$SHA_A"
    assert_exit 0 "$RC" "pinned run passes with the same exit 0"
    assert_not_contains "$OUT" "not pinned to a pushed SHA" "no unpinned warning with --expect-head"
    reset '[]'
    run_cw 7 --level 2
    assert_exit 8 "$RC" "unpinned checkpoint exit unchanged"
    reset '[]'
    run_cw 7 --level 2 --expect-head "$SHA_A"
    assert_exit 8 "$RC" "pinned checkpoint exit unchanged"
}
