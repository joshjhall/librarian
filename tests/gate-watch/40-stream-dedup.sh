# shellcheck shell=bash
# liveness stream dedup (#489) — golem-gate-watch tests (issue #564 split).
#
# Covers emit_transitions priming and re-gate dedup, liveness_stabilize, the summary cadence gate, and the heartbeat-interval coercion.
#
# Sourced by tests/golem-gate-watch.sh, which defines GATE_WATCH and sources
# tests/lib/gate-watch-sandbox.sh for the shared drivers BEFORE this file. This
# fragment only DEFINES test functions; the entry point dispatches them from its
# explicit ordered run_test list.

# --- Liveness stream dedup (#489) -------------------------------------------
# The --stream-liveness heartbeat used to re-emit every golem's line every poll,
# unconditionally, flooding live context. #489 routes it through liveness_stabilize
# -> emit_transitions (the gate channels' dedup) plus a slow aggregate summary. The
# four tests below cover the pure functions in isolation (never the infinite
# --stream-liveness loop — the setsid-free liveness-testing discipline).

# liveness_stabilize: the two mtime-heartbeat lines carry a volatile _fmt_age that
# ticks every poll and would defeat emit_transitions' per-golem message dedup.
# Stabilize drops the age to a stable class, so the SAME golem at the SAME class
# with a DIFFERENT age produces a byte-identical line. Every other liveness line
# (working / idle / died / gated) is already age-free and passes through verbatim.
test_liveness_stabilize_strips_age() {
    local out1 out2
    out1="$(
        source "$GATE_WATCH"
        liveness_stabilize "$(command printf 'golem-7\talive (process up, last activity 3m ago)\n')"
    )"
    out2="$(
        source "$GATE_WATCH"
        liveness_stabilize "$(command printf 'golem-7\talive (process up, last activity 12m ago)\n')"
    )"
    assert_equals "$out1" "$out2" \
        "Two different mtime ages stabilize to an identical line (the dedup key)"
    assert_contains "$out1" "golem-7"$'\t'"alive (process up)" \
        "The mtime heartbeat is canonicalized to the age-free class"
    assert_not_contains "$out1" "last activity" \
        "The volatile age substring is stripped"

    # The 'possible stall' mtime line strips its age too.
    local stall
    stall="$(
        source "$GATE_WATCH"
        liveness_stabilize "$(command printf 'golem-7\tpossible stall — no progress for 40m\n')"
    )"
    assert_contains "$stall" "golem-7"$'\t'"possible stall" "Stall line is canonicalized to age-free class"
    assert_not_contains "$stall" "40m" "The stall age is stripped"

    # A non-mtime line (already age-free) passes through unchanged.
    local passthru
    passthru="$(
        source "$GATE_WATCH"
        liveness_stabilize "$(command printf 'golem-7\talive, working (esc-to-interrupt active)\n')"
    )"
    assert_contains "$passthru" "golem-7"$'\t'"alive, working (esc-to-interrupt active)" \
        "An already-stable working line passes through verbatim"
}

# The transition-only contract the issue asks for (AC1, AC2, AC4): drive the real
# chained liveness_stabilize -> emit_transitions across ticks, exactly as the
# --stream-liveness arm wires it. One subshell because LAST_EMIT is module state.
#   1. prime (silent)
#   2. same class, DIFFERENT age -> suppressed (AC1: steady state emits nothing)
#   3. alive -> possible stall -> emits (AC2: a transition surfaces promptly)
#   4. -> alive, working -> emits (another class change)
#   5. -> idle at prompt -> emits (AC2 names working→idle explicitly)
#   6. -> gated -> emits (AC2 names →gated explicitly)
#   7. steady on gated -> suppressed
test_liveness_stream_dedup() {
    local out
    out="$(
        source "$GATE_WATCH"
        # 1. Prime a fresh, alive golem -> no output.
        command printf '[prime]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\talive (process up, last activity 1m ago)\n')")" 1
        # 2. Same class, the age has ticked on -> stabilized identical -> suppressed.
        command printf '[steady]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\talive (process up, last activity 9m ago)\n')")" 0
        # 3. Class flips to a stall -> emits.
        command printf '[stall]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\tpossible stall — no progress for 40m\n')")" 0
        # 4. Class flips to working -> emits.
        command printf '[working]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\talive, working (esc-to-interrupt active)\n')")" 0
        # 5. working -> idle at prompt -> emits (AC2 names this transition).
        command printf '[idle]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\t⚠ idle at prompt — process up, not advancing (check pane)\n')")" 0
        # 6. -> gated -> emits (AC2 names →gated).
        command printf '[gated]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\tgated — awaiting decision (not a stall)\n')")" 0
        # 7. Steady on gated -> suppressed.
        command printf '[steady2]'
        emit_transitions "$(liveness_stabilize "$(command printf 'golem-7\tgated — awaiting decision (not a stall)\n')")" 0
    )"
    # AC1: prime + both steady ticks emit nothing between their markers.
    assert_contains "$out" "[prime][steady][stall]" \
        "Steady state (same class, different age) emits nothing (#489 AC1)"
    assert_contains "$out" "[stall]golem-7"$'\t'"possible stall" \
        "A class change to possible stall emits promptly (#489 AC2)"
    assert_contains "$out" "[working]golem-7"$'\t'"alive, working (esc-to-interrupt active)" \
        "A class change to working emits"
    # AC2 names working→idle and →gated explicitly — each must surface promptly.
    assert_contains "$out" "[idle]golem-7"$'\t'"⚠ idle at prompt" \
        "A working→idle transition emits promptly (#489 AC2)"
    assert_contains "$out" "[gated]golem-7"$'\t'"gated — awaiting decision (not a stall)" \
        "A →gated transition emits promptly (#489 AC2)"
    # emit_transitions prints a trailing newline after each emitted line, so a
    # suppressed [steady2] tick leaves the gated line immediately followed by
    # newline + the [steady2] marker (nothing emitted between them).
    assert_contains "$out" "gated — awaiting decision (not a stall)"$'\n'"[steady2]" \
        "A steady gated class is suppressed on the next tick (no re-emit)"
}

# liveness_summary: the slow aggregate line that keeps the deduped stream from
# looking dead. Counts each class over a mixed snapshot; 'alive, working' and the
# mtime 'process up' heartbeat both count as alive. Empty snapshot -> no output.
test_liveness_summary_counts() {
    local out
    out="$(
        source "$GATE_WATCH"
        liveness_summary "$(command printf '%s\n' \
            'golem-1'$'\t''alive, working (esc-to-interrupt active)' \
            'golem-2'$'\t''alive (process up, last activity 2m ago)' \
            'golem-3'$'\t''⚠ idle at prompt — process up, not advancing (check pane)' \
            'golem-4'$'\t''possible stall — no progress for 40m' \
            'golem-5'$'\t''gated — awaiting decision (not a stall)' \
            'golem-6'$'\t''⚠ died — API error: terminal (401) (check pane)')"
    )"
    assert_contains "$out" "liveness-summary" "Summary line carries the aggregate id"
    assert_contains "$out" "2 alive, 1 idle, 1 stalled, 1 gated, 1 died (6 golems)" \
        "Class counts aggregate correctly (working+process-up both count as alive)"

    local empty
    empty="$(
        source "$GATE_WATCH"
        liveness_summary ""
    )"
    assert_output_empty "$empty" "An empty snapshot produces no summary line"
}

# summary_due: the cadence gate. Due at/above the interval; not due below; a 0 or
# non-numeric interval disables the summary (never crashes the watch on garbage
# GOLEM_LIVENESS_SUMMARY_INTERVAL).
test_summary_due() {
    # Two-arg calls via a sourced subshell; map exit status to 0(due)/1(not due).
    assert_equals "0" "$(
        source "$GATE_WATCH"
        summary_due 900 900 && echo 0 || echo 1
    )" \
        "Due when elapsed == interval"
    assert_equals "0" "$(
        source "$GATE_WATCH"
        summary_due 1200 900 && echo 0 || echo 1
    )" \
        "Due when elapsed > interval"
    assert_equals "1" "$(
        source "$GATE_WATCH"
        summary_due 300 900 && echo 0 || echo 1
    )" \
        "Not due when elapsed < interval"
    assert_equals "1" "$(
        source "$GATE_WATCH"
        summary_due 5000 0 && echo 0 || echo 1
    )" \
        "Interval 0 disables the summary (never due)"
    assert_equals "1" "$(
        source "$GATE_WATCH"
        summary_due 5000 abc && echo 0 || echo 1
    )" \
        "Non-numeric interval never crashes / is never due"
}

# summary_enabled (#489 review): gates even the ONE-TIME startup summary so
# "0 disables it" holds literally. Enabled for a positive numeric interval;
# disabled for 0, empty, or non-numeric.
test_summary_enabled() {
    assert_equals "0" "$(
        source "$GATE_WATCH"
        summary_enabled 900 && echo 0 || echo 1
    )" \
        "A positive interval enables the summary (startup line fires)"
    assert_equals "1" "$(
        source "$GATE_WATCH"
        summary_enabled 0 && echo 0 || echo 1
    )" \
        "Interval 0 disables the summary entirely, incl. the startup line"
    assert_equals "1" "$(
        source "$GATE_WATCH"
        summary_enabled "" && echo 0 || echo 1
    )" \
        "Empty interval disables the summary"
    assert_equals "1" "$(
        source "$GATE_WATCH"
        summary_enabled 15m && echo 0 || echo 1
    )" \
        "Non-numeric interval disables the summary (never crashes)"
}

# GOLEM_LIVENESS_SUMMARY_INTERVAL env-overridability (#489 review), mirroring
# test_liveness_threshold_env_overridable / test_pane_footer_lines_env_overridable:
# set the env var before sourcing and confirm it reaches the summary_interval
# tunable, catching a typo'd var name or broken `${VAR:-default}` wiring. The
# script assigns `summary_interval` at top level whether sourced or executed.
test_summary_interval_env_overridable() {
    # summary_interval is assigned at the sourced script's top level; shellcheck
    # cannot see across the `source`, so silence its not-assigned warning.
    # shellcheck disable=SC2154
    # Unset -> default 900.
    assert_equals "900" "$(
        unset GOLEM_LIVENESS_SUMMARY_INTERVAL
        source "$GATE_WATCH"
        command printf '%s' "$summary_interval"
    )" \
        "summary_interval defaults to 900 when the env var is unset"
    # Set -> honored. `export` so the sourced script reads it from the environment
    # (and so shellcheck sees the assignment as consumed, not dead — SC2034).
    assert_equals "120" "$(
        export GOLEM_LIVENESS_SUMMARY_INTERVAL=120
        source "$GATE_WATCH"
        command printf '%s' "$summary_interval"
    )" \
        "GOLEM_LIVENESS_SUMMARY_INTERVAL is env-overridable (reaches summary_interval)"
}

# heartbeat_interval numeric coercion (#489 review): a non-numeric
# GOLEM_HEARTBEAT_INTERVAL (a plausible typo like "15m") would abort the whole
# --stream-liveness watch on the `$((since_summary + heartbeat_interval))`
# arithmetic under `set -u`. The top-level guard coerces it back to 60 so the
# watch survives; a valid numeric value is honored unchanged.
test_heartbeat_interval_numeric_coercion() {
    # heartbeat_interval is assigned at the sourced script's top level (across the
    # `source` shellcheck cannot follow), so silence the not-assigned warning.
    # shellcheck disable=SC2154
    assert_equals "60" "$(
        export GOLEM_HEARTBEAT_INTERVAL=15m
        source "$GATE_WATCH"
        command printf '%s' "$heartbeat_interval"
    )" \
        "A non-numeric GOLEM_HEARTBEAT_INTERVAL is coerced to 60 (no watch crash)"
    assert_equals "30" "$(
        export GOLEM_HEARTBEAT_INTERVAL=30
        source "$GATE_WATCH"
        command printf '%s' "$heartbeat_interval"
    )" \
        "A valid numeric GOLEM_HEARTBEAT_INTERVAL is honored unchanged"
    # The arithmetic that would crash must be safe now: exercise it directly.
    assert_equals "60" "$(
        export GOLEM_HEARTBEAT_INTERVAL=notanumber
        source "$GATE_WATCH"
        since=0
        since=$((since + heartbeat_interval))
        command printf '%s' "$since"
    )" \
        "The cadence arithmetic no longer aborts under set -u on garbage input"
}

# Ghost filter (#446, Bug #2 Layer B): a golem torn down WITHOUT worktree-rm.sh
# leaves its `gate` line as its most-recent feed entry with no `reaped` line to
# supersede it — so feed_snapshot_live cross-checks golem_has_live_trace and drops
# a gated golem with NO on-disk/tmux trace left (no session, no worktree dir, no
# cache file). A golem WITH a cache-file trace (a live headless/container golem)
# is kept — its gate is real. The shared _run_once_snapshot helper stamps a cache
# trace per feed golem, so here we craft the ghost by hand: run `--once` directly
# against a repo where golem-1 has a feed gate but NO trace, and golem-2 has both.
test_ghost_gate_dropped_when_no_trace() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp
    tmp="$(command mktemp -d)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    local git_scrub=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
        GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)
    /usr/bin/env "${git_scrub[@]/#/-u}" \
        git -C "$tmp" init -q 2>/dev/null || return 1
    command mkdir -p "$tmp/.worktrees/.status"
    local ts
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-1","event":"gate","message":"needs permission"}\n' "$ts"
        command printf '{"ts":"%s","golem":"golem-2","event":"gate","message":"needs permission"}\n' "$ts"
    } >"$tmp/.worktrees/.status/feed.jsonl"
    # Only golem-2 gets a cache-file trace; golem-1 is a ghost (torn down, no trace).
    command printf '{"golem":"golem-2","issue":2}\n' >"$tmp/.worktrees/.status/golem-2.json"

    # A fake tmux whose `ls`/`has-session` report NO sessions, so a real host golem
    # cannot leak a trace in (mirrors the #436 hermetic-tmux guard elsewhere).
    local stub_bin real_bash real_jq real_git
    stub_bin="$tmp/stub-bin"
    command mkdir -p "$stub_bin"
    real_bash="$(command -v bash)"
    command ln -s "$real_bash" "$stub_bin/bash"
    real_git="$(command -v git)"
    command ln -s "$real_git" "$stub_bin/git"
    real_jq="$(command -v jq || true)"
    [ -n "$real_jq" ] && command ln -s "$real_jq" "$stub_bin/jq"
    command cat >"$stub_bin/tmux" <<'TMUX_STUB'
#!/usr/bin/env bash
case "$1" in
    ls) exit 0 ;;
    has-session) exit 1 ;;
    *) exit 0 ;;
esac
TMUX_STUB
    command chmod +x "$stub_bin/tmux"

    # Two more gated golems exercise the OTHER two KEEP probes of
    # golem_has_live_trace: golem-3 kept via an `issue-N.json` cache alias,
    # golem-4 kept via an on-disk worktree dir (no cache file of its own).
    {
        command printf '{"ts":"%s","golem":"golem-3","event":"gate","message":"needs permission"}\n' "$ts"
        command printf '{"ts":"%s","golem":"golem-4","event":"gate","message":"needs permission"}\n' "$ts"
    } >>"$tmp/.worktrees/.status/feed.jsonl"
    command printf '{"golem":"golem-3","issue":3}\n' >"$tmp/.worktrees/.status/issue-3.json"
    command mkdir -p "$tmp/.worktrees/issue-4"

    local out rc=0
    out="$(
        cd "$tmp" &&
            /usr/bin/env "${git_scrub[@]/#/-u}" -uBASH_ENV \
                PATH="$stub_bin" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once 2>/dev/null
    )" || rc=$?
    assert_equals "0" "$rc" "Ghost-filtered --once still exits 0"
    assert_not_contains "$out" "golem-1" \
        "A gated golem with no live trace (ghost) is dropped from BLOCKED (#446)"
    assert_contains "$out" "golem-2" \
        "A gated golem with a golem-N.json cache-file trace is kept (its gate is real)"
    assert_contains "$out" "golem-3" \
        "A gated golem kept via an issue-N.json cache alias trace is not dropped"
    assert_contains "$out" "golem-4" \
        "A gated golem kept via an on-disk worktree dir trace is not dropped"
}

# Repo-keyed ghost filter (#1538): the #446 trace probe reads THIS checkout's
# tmux/worktree/cache, so it may only judge a golem that is ours. _gw_qual_run
# builds the stub-tmux PATH (no session ever live) and runs `--once` in <cwd>;
# the feed lives at <status-dir>/feed.jsonl. Sets QUAL_OUT/QUAL_RC.
QUAL_OUT=""
QUAL_RC=0
_gw_qual_run() {
    local cwd="$1" stub_bin="$2" real_bash
    real_bash="$(command -v bash)"
    QUAL_RC=0
    QUAL_OUT="$(
        cd "$cwd" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uGIT_PREFIX -uGIT_OBJECT_DIRECTORY -uGIT_ALTERNATE_OBJECT_DIRECTORIES \
                -uBASH_ENV -uGOLEM_REPO PATH="$stub_bin" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                "$real_bash" "$GATE_WATCH" --once 2>/dev/null
    )" || QUAL_RC=$?
}

# _gw_qual_stub_bin <dir> — bash/git/jq symlinks plus a tmux reporting no sessions.
_gw_qual_stub_bin() {
    local stub_bin="$1"
    command mkdir -p "$stub_bin"
    command ln -s "$(command -v bash)" "$stub_bin/bash"
    command ln -s "$(command -v git)" "$stub_bin/git"
    command ln -s "$(command -v jq)" "$stub_bin/jq"
    command printf '%s\n' '#!/usr/bin/env bash' \
        'case "$1" in ls) exit 0 ;; has-session) exit 1 ;; *) exit 0 ;; esac' \
        >"$stub_bin/tmux"
    command chmod +x "$stub_bin/tmux"
}

# AC1: another repo's `golem-N@<repo>` gate is NOT dropped just because this
# checkout has no golem-N — its traces live in a checkout we cannot probe. A
# bare local ghost in the same feed is still dropped (the #446 filter holds).
test_foreign_qualified_gate_not_ghost_filtered() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
        git init -q "$tmp/repo" 2>/dev/null || return 1
    command mkdir -p "$tmp/repo/.worktrees/.status"
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-5","repo":"repoX-9","event":"gate","message":"foreign gate"}\n' "$ts"
        command printf '{"ts":"%s","golem":"golem-8","event":"gate","message":"local ghost"}\n' "$ts"
    } >"$tmp/repo/.worktrees/.status/feed.jsonl"
    # Membership is by whole key: a foreign key that is a strict suffix or a
    # strict prefix of the local one is still foreign, so its gate is surfaced,
    # not trace-probed (one per side of the space-delimited match).
    local local_key
    local_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/repo")" || return 1
    {
        command printf '{"ts":"%s","golem":"golem-4","repo":"%s","event":"gate","message":"suffix key"}\n' \
            "$ts" "${local_key#?}"
        command printf '{"ts":"%s","golem":"golem-2","repo":"%s","event":"gate","message":"prefix key"}\n' \
            "$ts" "${local_key%?}"
    } >>"$tmp/repo/.worktrees/.status/feed.jsonl"
    _gw_qual_stub_bin "$tmp/stub-bin"

    _gw_qual_run "$tmp/repo" "$tmp/stub-bin"
    assert_equals "0" "$QUAL_RC" "--once exits 0"
    assert_contains "$QUAL_OUT" "golem-5@repoX-9"$'\t'"foreign gate" \
        "another repo's gate with no local golem-5 trace stays BLOCKED (#1538)"
    assert_not_contains "$QUAL_OUT" "golem-8" \
        "a bare local gate with no trace is still dropped as a ghost (#446)"
    assert_contains "$QUAL_OUT" "golem-4@${local_key#?}"$'\t'"suffix key" \
        "a foreign key that is a suffix of the local key is not matched as local"
    assert_contains "$QUAL_OUT" "golem-2@${local_key%?}"$'\t'"prefix key" \
        "a foreign key that is a prefix of the local key is not matched as local"
}

# AC2, on a REAL submodule: golem-notify.sh's inline key derives from
# dirname(git-common-dir) = <super>/.git/modules, while repo_root (and so the
# reader's local key) is the superproject. A solo golem there stamps a key that
# prints QUALIFIED although the golem is ours, so its ghost must still be
# filtered — and its live gate still kept. A plain repo cannot exercise this:
# both derivations agree there, so the alias would never be consulted.
test_submodule_hook_key_keeps_ghost_filter() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts sup sub hook_key local_key g
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    g=(/usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR
        -uGIT_PREFIX -uGIT_OBJECT_DIRECTORY -uGIT_ALTERNATE_OBJECT_DIRECTORIES
        git -c user.name=t -c user.email=t@example.invalid -c protocol.file.allow=always
        -c init.defaultBranch=main -c commit.gpgsign=false)
    "${g[@]}" init -q "$tmp/subsrc" 2>/dev/null || return 1
    "${g[@]}" -C "$tmp/subsrc" commit -q --allow-empty -m init 2>/dev/null || return 1
    "${g[@]}" init -q "$tmp/super" 2>/dev/null || return 1
    "${g[@]}" -C "$tmp/super" commit -q --allow-empty -m init 2>/dev/null || return 1
    # This is the only coverage of the hook-key alias, so on CI (whose git is
    # known to support it) a failed add is a failure, never a quiet skip.
    if ! "${g[@]}" -C "$tmp/super" submodule add -q "$tmp/subsrc" sub >/dev/null 2>&1; then
        if [ -n "${CI:-}" ]; then
            assert_equals "added" "failed" "git submodule add of a local repo must work on CI"
        else
            skip_test "git cannot add a local submodule here"
        fi
        return 0
    fi
    sup="$tmp/super"
    sub="$sup/sub"

    # Run the REAL hook from inside the submodule (GOLEM_REPO unset, so it takes
    # its inline git-common-dir fallback) — a test that re-derived the key would
    # share any drift with the reader and could not see it. The hook roots its
    # feed at dirname(common-dir), i.e. <super>/.git/modules/.worktrees/.status.
    local notify hook_feed n
    notify="${GATE_WATCH%/*}/../hooks/golem-notify.sh"
    for n in 7 6; do
        (
            cd "$sub" &&
                command printf '%s' '{"message":"Claude needs your permission to use Bash"}' |
                /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                    -uGIT_PREFIX -uBASH_ENV -uGOLEM_REPO -uAGENT_ID -uGOLEM_EVENT_SINKS \
                    -uGOLEM_WORKTREE_DIR -uGOLEM_STATUS_DIR HOME="$tmp" GOLEM_ID="golem-$n" \
                    bash "$notify"
        ) >/dev/null 2>&1
    done
    hook_feed="$sup/.git/modules/.worktrees/.status/feed.jsonl"
    hook_key="$(command head -n 1 "$hook_feed" 2>/dev/null | jq -r '.repo // empty' 2>/dev/null)"
    assert_not_empty "$hook_key" "the real hook stamped a repo key from inside the submodule"
    [ -n "$hook_key" ] || return 0
    local_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$sup")" || return 1
    # Guard the premise: if the two keys agree, this case pins nothing.
    if [ "$hook_key" = "$local_key" ]; then
        assert_equals "diverged" "same" "submodule fixture must yield a hook key ($hook_key) != local key"
        return 0
    fi

    command mkdir -p "$sup/.worktrees/.status"
    ts="$(command date -u +%FT%TZ)"
    {
        command cat "$hook_feed"
        command printf '{"ts":"%s","golem":"golem-7","repo":"repoX-9","event":"gate","message":"foreign 7"}\n' "$ts"
    } >"$sup/.worktrees/.status/feed.jsonl"
    command printf '{"golem":"golem-6"}\n' >"$sup/.worktrees/.status/golem-6.json"
    _gw_qual_stub_bin "$tmp/stub-bin"

    _gw_qual_run "$sub" "$tmp/stub-bin"
    assert_equals "0" "$QUAL_RC" "--once exits 0 from inside a submodule"
    assert_not_contains "$QUAL_OUT" "golem-7@$hook_key" \
        "a local golem stamped with the hook-derived submodule key keeps the ghost filter (#1538)"
    # Not a branch discriminator (a foreign-path surface would also keep it):
    # it pins that the alias probe does not over-drop a golem with a trace.
    # The golem-7 ghost assertion above is the one that proves the probe ran.
    assert_contains "$QUAL_OUT" "golem-6@$hook_key" \
        "the same diverged key with a live local trace is kept"
    assert_contains "$QUAL_OUT" "golem-7@repoX-9"$'\t'"foreign 7" \
        "a foreign golem-7 is not judged by the local golem-7's (absent) trace"

    # The alias derives from the READER's cwd: from the superproject root the
    # common dir is <super>/.git, so the hook key is not provably local there and
    # the same ghost is surfaced — the fail-toward-surfacing direction, pinned so
    # a later change cannot flip it to a silent drop.
    _gw_qual_run "$sup" "$tmp/stub-bin"
    assert_equals "0" "$QUAL_RC" "--once exits 0 from the superproject root"
    assert_contains "$QUAL_OUT" "golem-7@$hook_key" \
        "from the superproject the submodule hook key is not local, so its gate is surfaced"
}

# AC2, no resolvable local key: from a cwd that is no git repo, golem_repo_id
# fails, feed_snapshot prints every repo'd line qualified, and _local_repo_keys
# is empty — no qualified id is provably ours, so each is surfaced (fail toward
# surfacing) while a bare ghost is still dropped by the trace probe. The CLI
# cannot reach this (with no root it resolves no feed at all), so the function
# is called on an explicit feed path from the sourced script.
test_no_local_key_surfaces_qualified_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    command mkdir -p "$tmp/nogit"
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-3","repo":"repoX-9","event":"gate","message":"keyless gate"}\n' "$ts"
        command printf '{"ts":"%s","golem":"golem-8","event":"gate","message":"bare ghost"}\n' "$ts"
    } >"$tmp/feed.jsonl"
    _gw_qual_stub_bin "$tmp/stub-bin"
    QUAL_RC=0
    QUAL_OUT="$(
        cd "$tmp/nogit" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uBASH_ENV -uGOLEM_REPO PATH="$tmp/stub-bin" \
                GIT_CEILING_DIRECTORIES="$tmp" GATE_WATCH="$GATE_WATCH" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                bash -c '. "$GATE_WATCH" && keys="$(_local_repo_keys)" &&
                    [ -z "$keys" ] && feed_snapshot_live "$1"' _ "$tmp/feed.jsonl" 2>/dev/null
    )" || QUAL_RC=$?
    assert_equals "0" "$QUAL_RC" "no local key resolves outside a git repo, and the live snapshot runs"
    assert_contains "$QUAL_OUT" "golem-3@repoX-9"$'\t'"keyless gate" \
        "with no resolvable local key a qualified gate is surfaced, not ghost-dropped (#1538)"
    assert_not_contains "$QUAL_OUT" "golem-8" \
        "a bare gate with no trace is still dropped as a ghost (#446)"
}

# Path (c) of _local_repo_keys (#1544): golem_repo_id resolves but the
# --git-common-dir probe fails, so only the repo_root key prints and the
# hook-derived submodule alias is missing. The gate stamped with that alias is
# then not provably local, so it must be SURFACED (the allowed direction), never
# dropped. The stub forces this state: it answers repo_root's superproject probe
# (--show-superproject-working-tree) and fails --git-common-dir. Failing only the
# latter in a plain repo would empty BOTH keys, since repo_root falls back to it.
test_only_root_key_surfaces_alias_gate() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local tmp ts real_git local_key alias_key keys_out
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    command mkdir -p "$tmp/nogit" "$tmp/super"
    real_git="$(command -v git)" || return 1
    _gw_qual_stub_bin "$tmp/stub-bin"
    command rm -f "$tmp/stub-bin/git"
    command printf '%s\n' '#!/usr/bin/env bash' \
        'case "$*" in' \
        "    *--show-superproject-working-tree*) printf '%s\\n' '$tmp/super'; exit 0 ;;" \
        '    *--git-common-dir*) exit 128 ;;' \
        "    *) exec '$real_git' \"\$@\" ;;" \
        'esac' >"$tmp/stub-bin/git"
    command chmod +x "$tmp/stub-bin/git"

    local_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/super")" || return 1
    alias_key="$(. "${GATE_WATCH%/*}/config.sh" && golem_repo_id "$tmp/super/.git/modules")" || return 1
    ts="$(command date -u +%FT%TZ)"
    {
        command printf '{"ts":"%s","golem":"golem-7","repo":"%s","event":"gate","message":"alias gate"}\n' "$ts" "$alias_key"
        command printf '{"ts":"%s","golem":"golem-8","repo":"%s","event":"gate","message":"local ghost"}\n' "$ts" "$local_key"
    } >"$tmp/feed.jsonl"

    QUAL_RC=0
    QUAL_OUT="$(
        cd "$tmp/nogit" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uBASH_ENV -uGOLEM_REPO PATH="$tmp/stub-bin" \
                GIT_CEILING_DIRECTORIES="$tmp" GATE_WATCH="$GATE_WATCH" \
                GOLEM_BLOCK_TTL=999999999999 GOLEM_WORKTREE_DIR=.worktrees \
                GOLEM_STATUS_DIR=.worktrees/.status \
                bash -c '. "$GATE_WATCH" && _local_repo_keys >"$2" &&
                    feed_snapshot_live "$1"' _ "$tmp/feed.jsonl" "$tmp/keys" 2>/dev/null
    )" || QUAL_RC=$?
    keys_out="$(command cat "$tmp/keys" 2>/dev/null)"
    assert_equals "0" "$QUAL_RC" "the live snapshot runs with only the repo_root key resolved"
    assert_equals "$local_key" "$keys_out" \
        "_local_repo_keys prints exactly the golem_repo_id key when --git-common-dir fails"
    assert_contains "$QUAL_OUT" "golem-7@$alias_key"$'\t'"alias gate" \
        "with the alias key unresolved, a gate under it is surfaced, not dropped (#1544)"
    assert_not_contains "$QUAL_OUT" "golem-8" \
        "a local-key gate with no trace is still dropped as a ghost (the probe ran)"
}

# Old git (#1551): rev-parse echoes --path-format at exit 0. The echoed option used
# to be hashed into a key (`--path-format_absolute-<hash>`), i.e. a "local" key no
# golem can stamp. No key must print, which is the surface-everything direction.
test_old_git_yields_no_local_key() {
    local tmp out rc=0
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
        git init -q "$tmp/repo" || return 1
    write_old_git_stub "$tmp/bin" || return 1
    out="$(
        cd "$tmp/repo" &&
            /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
                -uBASH_ENV -uGOLEM_REPO PATH="$tmp/bin:$PATH" GATE_WATCH="$GATE_WATCH" \
                bash -c '. "$GATE_WATCH" && _local_repo_keys' 2>&1
    )" || rc=$?
    assert_equals "0" "$rc" "_local_repo_keys fails soft on an old git"
    assert_equals "" "$out" "an old git yields no local key and no per-sweep noise"
}

# The CLI on an old git (#1551): the feed path is unresolvable, so a fresh gate used
# to vanish with no output at exit 0, which reads as "no gates open". The real-git
# run is the control that the fixture gate is one the CLI does surface.
test_old_git_cli_says_gates_are_not_reported() {
    local tmp mode out err
    tmp="$(command mktemp -d)" || return 1
    tmp="$(cd "$tmp" && command pwd -P)" || return 1
    # shellcheck disable=SC2064
    trap "command rm -rf '$tmp'" RETURN
    /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
        git init -q "$tmp/repo" || return 1
    write_old_git_stub "$tmp/bin" || return 1
    command mkdir -p "$tmp/repo/.worktrees/.status" "$tmp/repo/.worktrees/issue-7"
    command printf '{"ts":"%s","golem":"golem-7","event":"gate","message":"fresh gate"}\n' \
        "$(command date -u +%FT%TZ)" >"$tmp/repo/.worktrees/.status/feed.jsonl"

    out="$(_old_git_cli "$tmp" "$PATH" --once 2>"$tmp/err")"
    assert_contains "$out" "fresh gate" "control: the real git surfaces the gate"
    assert_equals "" "$(command cat "$tmp/err")" "control: the real git warns about nothing"
    for mode in --once --once-panes --once-liveness; do
        out="$(_old_git_cli "$tmp" "$tmp/bin:$PATH" "$mode" 2>"$tmp/err")"
        assert_equals "0" "$?" "$mode still exits 0 on an old git"
        err="$(command cat "$tmp/err")"
        assert_contains "$err" "git is older than 2.31" "$mode says gates are not being reported"
        assert_equals "1" "$(command grep -c 'older than 2.31' "$tmp/err")" "$mode says it once"
    done
    # Outside a repo the feed path is unresolvable too, but the git is not to blame.
    command mkdir -p "$tmp/nogit/repo"
    _old_git_cli "$tmp/nogit" "$PATH" --once >/dev/null 2>"$tmp/err"
    assert_equals "0" "$?" "--once exits 0 outside a repo"
    assert_not_contains "$(command cat "$tmp/err")" "older than 2.31" "a working git outside a repo is not called old"
}

# _old_git_cli <tmp> <PATH> <mode> — run the gate-watch CLI inside <tmp>/repo. The
# ceiling keeps git from finding a repo above <tmp>.
_old_git_cli() {
    (cd "$1/repo" &&
        /usr/bin/env -uGIT_DIR -uGIT_INDEX_FILE -uGIT_WORK_TREE -uGIT_COMMON_DIR \
            -uBASH_ENV -uGOLEM_REPO -uGOLEM_ORCHESTRATOR -uCLAUDE_CODE_SESSION_ID \
            GIT_CEILING_DIRECTORIES="$1" \
            PATH="$2" GOLEM_WORKTREE_DIR=.worktrees GOLEM_STATUS_DIR=.worktrees/.status \
            bash "$GATE_WATCH" "$3")
}

# API-error death matcher (#446, Bug #4): pane_is_api_error matches the Claude Code
# `API Error <4xx/5xx>` signature in the wider scrollback window, while an ACTIVE
# run-spinner in the footer vetoes it (a working golem reading an old error is not
# dead), and prose mentioning "api error" without a code does not match. The
# classifier splits retriable (429/5xx) from terminal (auth/quota 4xx).
test_pane_is_api_error() {
    local died term_pane working prose
    died=$'work output\nAPI Error: Request rejected (429)\n\n  Try again\n⏵⏵ auto mode on'
    term_pane=$'API Error: 403 Forbidden\n\n⏵⏵ auto mode on'
    working=$'API Error: Request rejected (429)\n· Doing work (esc to interrupt)'
    prose=$'we discussed an api error earlier\n\n⏵⏵ auto mode on'

    assert_equals "0" "$(_pane_rc pane_is_api_error "$died")" \
        "A 429 API-error scrollback with a bare footer matches (died)"
    assert_equals "0" "$(_pane_rc pane_is_api_error "$term_pane")" \
        "A 403 API-error scrollback matches (terminal death)"
    assert_equals "1" "$(_pane_rc pane_is_api_error "$working")" \
        "The same error WITH an active run-spinner is NOT a death (spinner vetoes)"
    assert_equals "1" "$(_pane_rc pane_is_api_error "$prose")" \
        "Prose mentioning 'api error' without a status code is NOT a death"

    # A 5xx (overloaded/server) is transient too — the `5??` glob arm, distinct
    # from the literal 429. Pins that a 529/500 is retriable, not terminal.
    local overloaded
    overloaded=$'API Error: 529 Overloaded\n\n⏵⏵ auto mode on'
    assert_equals "0" "$(_pane_rc pane_is_api_error "$overloaded")" \
        "A 529 API-error scrollback matches (transient overload death)"

    # Classification: retriable (429 + 5xx) vs terminal (other 4xx).
    local rc_class fivexx_class term_class
    rc_class="$(
        source "$GATE_WATCH"
        pane_api_error_class "$died"
    )"
    fivexx_class="$(
        source "$GATE_WATCH"
        pane_api_error_class "$overloaded"
    )"
    term_class="$(
        source "$GATE_WATCH"
        pane_api_error_class "$term_pane"
    )"
    assert_equals "retriable (429)" "$rc_class" "429 classifies as retriable"
    assert_equals "retriable (529)" "$fivexx_class" "a 5xx code classifies as retriable (the 5?? arm, not just 429)"
    assert_equals "terminal (403)" "$term_class" "403 classifies as terminal"
}

# End-to-end death dispatch (#446, Bug #4): drive the REAL panes_snapshot() via
# `--once-panes` to pin that a died-on-API-error pane emits the DIED label with its
# retriable/terminal class, AND that the death read is dispatched BEFORE
# pane_is_turn_end — a died pane also paints the bare `auto mode on` footer, so the
# more-specific death must win, never downgraded to turn-end.
test_panes_snapshot_died_dispatch() {
    _run_panes_snapshot_tmux "API Error: Request rejected (429)"$'\n'"⏺ stopped"$'\n'"  ⏵⏵ auto mode on"
    assert_equals "0" "$PANES_RC" "panes_snapshot exits 0 for a died pane"
    assert_contains "$PANES_OUT" "golem-9"$'\t'"⚠ died — API error: retriable (429) (check pane)" \
        "A died-on-429 pane emits the DIED label with a retriable class end-to-end"
    assert_not_contains "$PANES_OUT" "idle at prompt" \
        "A died pane is NOT downgraded to turn-end/idle (death wins)"

    # A terminal (auth) death classifies distinctly.
    _run_panes_snapshot_tmux "API Error: 401 Unauthorized"$'\n'"  ⏵⏵ auto mode on"
    assert_contains "$PANES_OUT" "golem-9"$'\t'"⚠ died — API error: terminal (401) (check pane)" \
        "A died-on-401 pane emits the DIED label with a terminal class"

    # A plan-gate + a stale error in scrollback: the modal gate still wins (death
    # is dispatched after the three modal matchers, before turn-end only).
    _run_panes_snapshot_tmux "API Error: 429"$'\n'"1. Yes, and use auto mode"$'\n'"  ⏵⏵ auto mode on"
    assert_contains "$PANES_OUT" "golem-9"$'\t'"plan gate — ExitPlanMode awaiting approval" \
        "A plan overlay wins over a scrollback error (modal gates precede the death read)"
    assert_not_contains "$PANES_OUT" "died — API error" \
        "A plan+error pane is NOT labelled a death (modal wins)"
}

# GOLEM_PANE_FOOTER_LINES env-override (#458, mirroring
# test_liveness_threshold_env_overridable for GOLEM_STALL_THRESHOLD): every pane
# matcher #458 names scopes its match to the last $pane_footer_lines lines, where
# `pane_footer_lines="${GOLEM_PANE_FOOTER_LINES:-8}"` is read once at source time.
# No prior test set the env var to a non-default value, so a regression that
# silently ignored it (typo'd var name, value never reaching the sourced context)
# would go uncaught. This pins the ${VAR:-default} wiring in BOTH directions
# (shrink hides an in-default-window trigger; enlarge reveals an
# out-of-default-window one) across ALL SIX footer-keyed matchers — the five named
# in #458 (pane_is_gate, pane_is_fork, pane_is_plan_gate, pane_is_turn_end,
# pane_liveness_class) plus pane_pending_own_work (#517) — so a per-matcher
# hardcoded 8 (not reading the shared var) is caught in any one of them, not just a
# single wiring point. _pane_rc sources
# the script in a subshell, so the GOLEM_PANE_FOOTER_LINES= prefix reaches that
# source-time read. (pane_is_api_error, added in #446, keys its PRIMARY match off
# $pane_error_lines and uses $pane_footer_lines only for its spinner-veto guard,
# so it is out of #458's footer-window scope.)
test_pane_footer_lines_env_overridable() {
    local four nine

    # Shrink direction: a trigger 5 lines from the bottom is INSIDE the default
    # 8-line window (match) but OUTSIDE a shrunk 3-line window (no match).
    # Flipping match->no-match as the window shrinks proves the smaller value
    # took effect. Exercised on the two rc-returning gate matchers.
    four=$'f1\nf2\nf3\nf4'
    assert_equals "0" "$(_pane_rc pane_is_gate "Do you want to proceed?"$'\n'"$four")" \
        "pane_is_gate: a gate 5 lines up matches under the default 8-line window"
    assert_equals "1" \
        "$(GOLEM_PANE_FOOTER_LINES=3 _pane_rc pane_is_gate "Do you want to proceed?"$'\n'"$four")" \
        "pane_is_gate: GOLEM_PANE_FOOTER_LINES=3 shrinks the window so the same gate falls outside it"
    assert_equals "0" "$(_pane_rc pane_is_plan_gate "Here is Claude's plan:"$'\n'"$four")" \
        "pane_is_plan_gate: a plan overlay 5 lines up matches under the default 8-line window"
    assert_equals "1" \
        "$(GOLEM_PANE_FOOTER_LINES=3 _pane_rc pane_is_plan_gate "Here is Claude's plan:"$'\n'"$four")" \
        "pane_is_plan_gate: GOLEM_PANE_FOOTER_LINES=3 shrinks the window so the same plan overlay falls outside it"

    # Enlarge direction: a trigger 10 lines from the bottom is OUTSIDE the
    # default 8-line window (no match) but INSIDE an enlarged 12-line window
    # (match). Exercised on the remaining rc matchers (fork, turn_end) plus the
    # string-returning classifier (liveness_class emits "" vs "idle").
    nine=$'g1\ng2\ng3\ng4\ng5\ng6\ng7\ng8\ng9'
    assert_equals "1" "$(_pane_rc pane_is_fork "Enter to select · ↑/↓ to navigate"$'\n'"$nine")" \
        "pane_is_fork: a fork footer 10 lines up falls outside the default 8-line window"
    assert_equals "0" \
        "$(GOLEM_PANE_FOOTER_LINES=12 _pane_rc pane_is_fork "Enter to select · ↑/↓ to navigate"$'\n'"$nine")" \
        "pane_is_fork: GOLEM_PANE_FOOTER_LINES=12 enlarges the window so the same fork falls inside it"
    assert_equals "1" "$(_pane_rc pane_is_turn_end "  ⏵⏵ auto mode on"$'\n'"$nine")" \
        "pane_is_turn_end: an idle footer 10 lines up falls outside the default 8-line window"
    assert_equals "0" \
        "$(GOLEM_PANE_FOOTER_LINES=12 _pane_rc pane_is_turn_end "  ⏵⏵ auto mode on"$'\n'"$nine")" \
        "pane_is_turn_end: GOLEM_PANE_FOOTER_LINES=12 enlarges the window so the same idle footer falls inside it"
    # pane_pending_own_work (#517) reads the same shared $pane_footer_lines, so a
    # per-matcher hardcoded 8 would go uncaught without exercising it here too. An
    # own-work token 10 lines up is outside the default window (no match) but inside
    # the enlarged 12-line one (match).
    assert_equals "1" "$(_pane_rc pane_pending_own_work "· 1 monitor"$'\n'"$nine")" \
        "pane_pending_own_work: an own-work token 10 lines up falls outside the default 8-line window"
    assert_equals "0" \
        "$(GOLEM_PANE_FOOTER_LINES=12 _pane_rc pane_pending_own_work "· 1 monitor"$'\n'"$nine")" \
        "pane_pending_own_work: GOLEM_PANE_FOOTER_LINES=12 enlarges the window so the same token falls inside it"

    # pane_liveness_class returns a CLASS STRING, not an rc — capture stdout via a
    # sourced subshell. The env var is set BEFORE `source` (as _pane_rc does it)
    # so the source-time `pane_footer_lines="${GOLEM_PANE_FOOTER_LINES:-8}"` read
    # picks it up — NOT assigned to pane_footer_lines directly, which would bypass
    # the very ${VAR:-default} wiring under test. Same enlarge direction: the idle
    # footer 10 lines up is unclassified ("") under the default window, "idle"
    # once the enlarged window covers it.
    assert_equals "" \
        "$( (
            source "$GATE_WATCH"
            pane_liveness_class "  ⏵⏵ auto mode on"$'\n'"$nine"
        ) 2>/dev/null)" \
        "pane_liveness_class: an idle footer 10 lines up is unclassified under the default 8-line window"
    assert_equals "idle" \
        "$( (
            export GOLEM_PANE_FOOTER_LINES=12
            source "$GATE_WATCH"
            pane_liveness_class "  ⏵⏵ auto mode on"$'\n'"$nine"
        ) 2>/dev/null)" \
        "pane_liveness_class: GOLEM_PANE_FOOTER_LINES=12 enlarges the window so the same idle footer classifies idle"
}

# --- Gates already open at (re)arm (#1090) ------------------------------------
# Both gate streams PRIME on their first poll: whatever is open is recorded and
# NOT emitted. An orchestrator that re-arms after every event therefore never
# heard about a golem that was already waiting — three golems sat unreported in
# one session. `--emit-existing` emits that startup snapshot once. These drive
# the REAL drive arms (GW_MODE / GW_POLLS in the sandbox), not emit_transitions
# alone, because the defect lived in the arm's hardcoded `1`.
#
# Every "stays quiet" assertion is paired with a flag-on run over the IDENTICAL
# fixture that does emit, so a quiet result cannot mean a broken fixture.

# Feed channel: a fresh gate present at startup.
test_stream_emit_existing_feed() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local gate='{"golem":"golem-4","event":"gate","message":"push gate"}'

    GW_MODE="--stream --emit-existing" _run_once_snapshot 999999999999 "$gate"
    assert_contains "$SNAP_OUT" "golem-4"$'\t' \
        "--stream --emit-existing surfaces a gate already open at startup (#1090)"

    GW_MODE="--stream" _run_once_snapshot 999999999999 "$gate"
    assert_not_contains "$SNAP_OUT" "golem-4" \
        "--stream without the flag still primes silently (quiet human restart kept)"
}

# Feed channel, emit-once: the --stream arm takes the same startup-only prime as
# --stream-panes (below), so it needs the same later-poll dedup guard. Three
# polls; the gate line must appear exactly once, at startup.
test_stream_emit_existing_feed_emits_once() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local gate='{"golem":"golem-4","event":"gate","message":"push gate"}' n

    GW_POLLS=3 GW_MODE="--stream --emit-existing" _run_once_snapshot 999999999999 "$gate"
    assert_contains "$SNAP_OUT" "[poll3]" \
        "Feed run reached the third poll (vacuity guard for the later-poll assertion)"
    assert_contains "${SNAP_OUT%%\[poll2\]*}" "golem-4"$'\t' \
        "Feed: the open gate is emitted at startup"
    assert_not_contains "${SNAP_OUT#*\[poll2\]}" "golem-4" \
        "Feed: ...and NOT re-emitted on polls 2 or 3"
    n="$(command printf '%s\n' "$SNAP_OUT" | command grep -o 'golem-4' | command wc -l)"
    assert_equals "1" "$((n + 0))" "Feed: the gate line appears exactly once across three polls"
}

# Two repos' golem-16 in one merged feed (#1527): emit_transitions keys its
# dedup map on the id column, so a golem-only id would hold ONE slot for two
# gates and flip between their messages, re-pushing each poll. Qualified ids give
# each gate its own slot: both are emitted at startup, each exactly once.
test_stream_cross_repo_same_id_dedup() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (feed_snapshot no-ops without jq)"
        return 0
    fi
    local a='{"golem":"golem-16","repo":"repoA-1","event":"gate","message":"gate A"}'
    local b='{"golem":"golem-16","repo":"repoB-2","event":"gate","message":"gate B"}' n

    GW_POLLS=3 GW_MODE="--stream --emit-existing" _run_once_snapshot 999999999999 "$a" "$b"
    assert_contains "$SNAP_OUT" "[poll3]" "Feed run reached the third poll (vacuity guard)"
    assert_contains "$SNAP_OUT" "golem-16@repoA-1"$'\t'"gate A" "repo A's gate is emitted"
    assert_contains "$SNAP_OUT" "golem-16@repoB-2"$'\t'"gate B" "repo B's gate is emitted"
    n="$(command printf '%s\n' "$SNAP_OUT" | command grep -o 'golem-16@' | command wc -l)"
    assert_equals "2" "$((n + 0))" "each repo's gate appears exactly once across three polls"
}

# Pane channel: a plan gate (the golem-3 row of #1090) present at startup.
test_stream_panes_emit_existing_plan_gate() {
    local plan="Would you like to proceed?"$'\n'"❯ 1. Yes, and use auto mode"

    GW_MODE="--stream-panes --emit-existing" _run_panes_snapshot_tmux "$plan"
    assert_contains "$PANES_OUT" "golem-9"$'\t' \
        "--stream-panes --emit-existing surfaces a plan gate already open at startup (#1090)"

    GW_MODE="--stream-panes" _run_panes_snapshot_tmux "$plan"
    assert_not_contains "$PANES_OUT" "golem-9" \
        "--stream-panes without the flag still primes silently"
}

# --emit-existing lifts the prime on the STARTUP poll only. A gate it emits must
# then be deduped like any standing gate: a regression that passed prime=0 to
# every poll would re-push it each cycle, and the startup-only cases above (one
# poll) cannot see that. Three polls; the line must appear exactly once, at
# startup.
test_stream_panes_emit_existing_emits_once() {
    local plan="Would you like to proceed?"$'\n'"❯ 1. Yes, and use auto mode"
    local later n

    GW_POLLS=3 GW_MODE="--stream-panes --emit-existing" _run_panes_snapshot_tmux "$plan"
    assert_contains "$PANES_OUT" "[poll3]" \
        "The run reached the third poll (vacuity guard for the later-poll assertion)"
    assert_contains "${PANES_OUT%%\[poll2\]*}" "golem-9"$'\t' \
        "The open gate is emitted at startup"
    later="${PANES_OUT#*\[poll2\]}"
    assert_not_contains "$later" "golem-9" \
        "...and NOT re-emitted on polls 2 or 3 (standing gate stays deduped)"
    n="$(command printf '%s\n' "$PANES_OUT" | command grep -o 'golem-9' | command wc -l)"
    assert_equals "1" "$((n + 0))" "The gate line appears exactly once across three polls"
}

# Pane channel, a golem idle at re-arm (operator-requested). --emit-existing must
# NOT bypass the #447 debounce — one idle-looking poll is not yet an idle golem —
# and the idle must still surface on the next confirmed poll. Two polls via the
# stub sleep; `[poll2]` splits startup output from the second poll's.
#
# Measured while writing this: the idle case behaves the SAME without the flag.
# A fresh watcher starts with an empty debounce set, so an idle pane is never in
# the primed snapshot, and it surfaces on poll 2 either way. This case therefore
# pins debounce-preservation, not the flag; the default run is asserted too, so
# that equivalence is recorded rather than assumed.
test_stream_panes_idle_debounce_survives_emit_existing() {
    local idle="  ⏵⏵ auto mode on" mode
    for mode in "--stream-panes --emit-existing" "--stream-panes"; do
        GW_POLLS=2 GW_MODE="$mode" _run_panes_snapshot_tmux "$idle"
        assert_contains "$PANES_OUT" "[poll2]" \
            "$mode: the run reached the second poll (vacuity guard for the startup assertion)"
        assert_not_contains "${PANES_OUT%%\[poll2\]*}" "golem-9" \
            "$mode: an unconfirmed idle is NOT emitted at startup (#447 debounce kept)"
        assert_contains "${PANES_OUT#*\[poll2\]}" "golem-9"$'\t'"⚠ idle at prompt" \
            "$mode: ...and IS emitted on the next confirmed poll (#447)"
    done
}

# Pane channel: a golem that stopped on an API error before the re-arm — the
# shape of the stall behind the idle request above. Unlike a plain idle, the
# #446 DIED line is a real gate that skips the debounce, so it IS in the primed
# snapshot: the default prime hides it until it clears, which never happens
# without a human. This is the idle-at-rearm case the flag actually changes.
test_stream_panes_emit_existing_died_at_rearm() {
    local died="API Error: Request rejected (429)"$'\n'"⏺ stopped"$'\n'"  ⏵⏵ auto mode on"

    GW_POLLS=2 GW_MODE="--stream-panes --emit-existing" _run_panes_snapshot_tmux "$died"
    assert_contains "${PANES_OUT%%\[poll2\]*}" "golem-9"$'\t' \
        "--emit-existing surfaces a golem stopped on an API error at startup (#1090)"

    GW_POLLS=2 GW_MODE="--stream-panes" _run_panes_snapshot_tmux "$died"
    assert_contains "$PANES_OUT" "[poll2]" \
        "Default run reached the second poll (vacuity guard)"
    assert_not_contains "$PANES_OUT" "golem-9" \
        "Without the flag the stopped golem is primed and stays silent across polls"
}

# The flag is accepted only where it means something, and nothing else is
# accepted at all — an ignored typo would silently restore the prime.
# Every call is bounded: a regression that ACCEPTS the args starts a stream that
# never exits, so unbounded it would hang the suite instead of failing it.
test_emit_existing_rejected_elsewhere() {
    local out rc mode
    for mode in --once --once-panes --once-liveness --stream-liveness; do
        rc=0
        out="$(bounded_run 10 bash "$GATE_WATCH" "$mode" --emit-existing 2>&1)" || rc=$?
        assert_equals "2" "$rc" "$mode --emit-existing exits 2"
        assert_contains "$out" "--emit-existing applies only to" \
            "$mode --emit-existing names the modes it applies to"
    done
    rc=0
    out="$(bounded_run 10 bash "$GATE_WATCH" --stream --emit-existnig 2>&1)" || rc=$?
    assert_equals "2" "$rc" "A misspelled second arg exits 2 rather than being ignored"
    assert_contains "$out" "unknown option" "...with a message naming it"
    rc=0
    out="$(bounded_run 10 bash "$GATE_WATCH" --stream --emit-existing junk 2>&1)" || rc=$?
    assert_equals "2" "$rc" "A trailing extra arg exits 2 rather than being ignored"
    assert_contains "$out" "unexpected argument" "...with a message naming it"
}
