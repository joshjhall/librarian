#!/usr/bin/env bash
# config.sh — shared, env-overridable configuration for the workflow plugin's
# bundled golem/worktree scripts. Source this near the top of every script:
#
#     SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
#     # shellcheck source=./config.sh
#     . "$SCRIPT_DIR/config.sh"
#
# These scripts were de-coupled from the containers repo's justfile so the
# golem/worktree flow runs WITHOUT `just` — on a host, on bare Linux, or inside
# a devcontainer. Every tunable below has a sane default and is overridable from
# the environment, so a project can relocate worktrees or rename branches
# without editing the scripts.
#
# Each can also be set in librarian.toml (#1388). The environment wins over both
# files, and a file wins over the default here. The key of each variable is in
# docs/librarian-config.md. An unusable file makes this file RETURN 4, so a script
# without `set -e`, or with its own meaning for exit 4, sources it as
# `. "$SCRIPT_DIR/config.sh" || exit N`, where N is its code for "cannot tell".
#
# Tunables (all overridable via the environment):
#   GOLEM_WORKTREE_DIR   Directory (repo-root-relative) holding per-issue
#                        worktrees.                      Default: .worktrees
#   GOLEM_STATUS_DIR     Directory holding golem status JSON + feed.jsonl.
#                        Default: <GOLEM_WORKTREE_DIR>/.status
#   GOLEM_WORK_MAX_AGE   Seconds a background-work registry entry may sit before
#                        it is reaped as leaked (#949). Deliberately distinct
#                        from GOLEM_STALL_THRESHOLD.       Default: 3600
#   MERGE_QUEUE_MAX_ATTEMPTS
#                        Rebase-retry cap for ship-issue's L3-L4 merge on a
#                        moved base (merge-queue.sh, #1277).      Default: 3
#   MERGE_QUEUE_LOCK_MAX_AGE
#                        Seconds the per-repo merge lock may be held before
#                        any golem may reap it. Must cover one final pipeline
#                        plus the pre-push suite.               Default: 7200
#   MERGE_QUEUE_WAIT     Seconds one `merge-queue.sh acquire` call waits for a
#                        busy lock; under the Bash tool's 600s per-call cap,
#                        the caller re-invokes on lock=busy.     Default: 300
#   MERGE_QUEUE_UNKNOWN_POLLS
#                        Extra reads `merge-queue.sh classify` makes while
#                        GitHub still reports mergeStateStatus UNKNOWN (it is
#                        computed lazily after a base moves, #1316). Default: 3
#   MERGE_QUEUE_UNKNOWN_SLEEP
#                        Seconds between those reads.            Default: 3
#   GOLEM_EVENT_SINKS    Space/comma-separated list of http(s):// endpoints the
#                        golem-notify.sh Notification hook POSTs each classified
#                        event to, IN ADDITION to feed.jsonl (which is always
#                        written). Empty/unset ⇒ feed only, no network calls —
#                        byte-for-byte the pre-#406 behavior. Each POST is
#                        best-effort and bounded (never blocks the golem).
#                                                          Default: (empty)
#   GOLEM_EVENT_SINK_TIMEOUT
#                        Per-POST connect+total timeout (seconds) for each
#                        GOLEM_EVENT_SINKS endpoint, so a slow/dead sink can
#                        never wedge the golem.            Default: 2
#   GOLEM_EVENT_LISTEN_ADDR
#                        Bind address of golem-event-listener (the #407 receiver
#                        that appends POSTed events into feed.jsonl). Loopback by
#                        default so it is not reachable off-host unless the
#                        operator deliberately widens it.  Default: 127.0.0.1
#   GOLEM_EVENT_LISTEN_PORT
#                        Bind port of golem-event-listener; the port a container
#                        golem's GOLEM_EVENT_SINKS points at.  Default: 8787
#   GOLEM_EVENT_MAX_BODY Max accepted request-body size (bytes) for the listener,
#                        so an oversized POST is rejected, not buffered.
#                                                          Default: 65536
#   GOLEM_BRANCH_PREFIX  Branch-name prefix; the branch for issue N is
#                        "<prefix><N>".                  Default: feature/issue-
#   GOLEM_LEVEL          Autonomy level (1-4) baked into a golem's launch line
#                        by golem-launch.sh. Overridden per-call by
#                        `launch/print <N> --level M`.   Default: 4
#   GOLEM_MODEL          Model passed (via `--model`) to every `claude`
#                        invocation in a golem's launch line — both the
#                        next-issue and ship-issue calls. Unset → NO `--model`
#                        is emitted, so the golem inherits the operator/session
#                        default (typically Opus) and the launch line is
#                        byte-identical to the pre-knob behavior. Set (e.g.
#                        `GOLEM_MODEL=sonnet`) to run the whole multi-hour
#                        pipeline on a cheaper model.     Default: (unset)
#   GOLEM_ORCHESTRATOR   This orchestrator's owner id (#1360, golem-owner.sh):
#                        golem-launch.sh stamps it on every golem it starts, and
#                        every write on a golem is refused unless the ids match.
#                        Pin it at /workflow:orchestrate start — /clear can mint
#                        a new CLAUDE_CODE_SESSION_ID. Deliberately has NO `:=`
#                        default line below: unset must fall through to
#                        CLAUDE_CODE_SESSION_ID, then to empty (a human).
#                                                          Default: (unset)
#   GOLEM_BASE_REF       The ref new worktree branches fork from.
#                        Default: origin/main, whatever origin's default branch
#                        is. A repo with another one must set branch.base_ref.
#   LIBRARIAN_HARNESS_<ID>
#                        Explicit path override for one workflow.js harness
#                        resolved by harness-stage.sh (#973), where <ID> is the
#                        harness id upper-cased with `-` → `_`: e.g.
#                        LIBRARIAN_HARNESS_SHIP_ISSUE,
#                        LIBRARIAN_HARNESS_CODE_REVIEWER. Takes precedence over
#                        both the dev-checkout and installed-cache probes, and
#                        SHORT-CIRCUITS them — so a value pointing nowhere is a
#                        hard refusal (exit 3) naming the override, not a silent
#                        fallthrough. `harness-stage.sh list` prints the ids.
#                                                          Default: (unset)
#   GOLEM_WORKTREE_LOCAL_FILES
#                        Space-separated list of gitignored, machine-local files
#                        copied from the main checkout into a fresh worktree so a
#                        push from inside it has what it needs (e.g. .env,
#                        .claude/settings.local.json). Empty disables copying.
#                        Default: ".env .claude/settings.local.json"
#   GOLEM_STALL_THRESHOLD
#                        Liveness window, seconds. A golem with no detectable
#                        progress (worktree / status-cache activity) for longer
#                        than this is flagged a *possible stall* (SOFT, advisory
#                        — never auto-killed).            Default: 1200 (20 min)
#   GOLEM_HEARTBEAT_INTERVAL
#                        Poll interval for the liveness stream (--stream-liveness),
#                        seconds.                         Default: 60
#   GOLEM_LIVENESS_SUMMARY_INTERVAL
#                        Cadence of the aggregate one-line liveness summary on
#                        --stream-liveness, seconds; 0 disables it. The per-golem
#                        heartbeat is transition-deduped (#489), so this is the
#                        only periodic positive signal.    Default: 900 (15 min)
#   GOLEM_INBOX_WAIT     Per-call ceiling, seconds, of golem-inbox.sh `consume`'s
#                        bounded-blocking read (the orchestrator-brokered gate
#                        reverse channel, #227). Kept below the Bash tool's 600s
#                        call ceiling; a golem re-invokes `consume` in a loop on
#                        the NO-DECISION sentinel so "wait indefinitely" holds
#                        without any single call hitting the ceiling.
#                                                          Default: 300 (5 min)
#   GOLEM_INBOX_POLL     Poll interval, seconds, of `consume`'s inner loop while
#                        it waits for a matching decision.  Default: 3
#   GOLEM_MODE_FIX_ATTEMPTS
#                        Max mode-cycle keystrokes golem-mode-check.sh --fix will
#                        send to ONE golem in a single run before giving up and
#                        escalating. Bounds the #659 auto-correct so a genuine
#                        mode-lock (the keystroke does not stick) escalates to the
#                        operator instead of becoming an infinite keystroke loop.
#                                                          Default: 3
#   GOLEM_MODE_CHECK_INTERVAL
#                        Poll interval, seconds, of golem-mode-check.sh --watch.
#                        Drift is corrected within one poll rather than at
#                        operator noticing.                Default: 60
#   GOLEM_SWEEP_INTERVAL Cadence, seconds, of the orchestrator's Phase M status
#                        sweep (golem-status.sh --watch; opt-in since #485,
#                        was default-on #304). Env OVERRIDE for
#                        the level-scaled default: unset -> the per-level cadence
#                        from autonomy-resolve.sh (L1 180 / L2 300 / L3 480 / L4
#                        900). Deliberately has NO `:=` default line below — its
#                        absence must fall through to the resolver, so
#                        golem-status.sh reads it directly rather than defaulting
#                        it here.                          Default: (unset)
#   BIFROST_URL          Base URL of the Bifrost gateway's ADMIN API, used by
#                        token-report.sh (#781). REQUIRED — deliberately has no
#                        default, because there is no correct one to guess: the
#                        issue's AC5 forbids a hardcoded hostname, and the
#                        obvious candidate is wrong. ANTHROPIC_BASE_URL points at
#                        the *proxy* path (…/anthropic); `/api/logs/stats` under
#                        it returns the web UI's HTML shell with HTTP 200, not
#                        JSON — a silent wrong answer, the exact failure class
#                        #781 exists to prevent. Point this at the gateway ROOT
#                        (e.g. https://bifrost.example). Unset ⇒ usage error
#                        (exit 2), which is distinct from unreachable (77).
#                                                          Default: (unset)
#   TOKEN_REPORT_TIMEOUT
#                        Per-request connect+total timeout, seconds, for every
#                        token-report.sh gateway call. The aggregate endpoint
#                        answers in ~16ms, so this bounds a hung/black-holed
#                        gateway rather than slow work.     Default: 30
#   TOKEN_REPORT_RECONCILE_PCT
#                        Reconciliation tolerance, PERCENT of the unfiltered
#                        request total. token-report.sh sums the per-model
#                        request counts and compares them against the same
#                        window queried unfiltered; a gap wider than this is a
#                        hard failure (exit 1). A COMPLETE model list reconciles
#                        EXACTLY (measured delta 0), so the tolerance is headroom,
#                        not an observed need — it absorbs a request the gateway
#                        attributes to no model without turning that into a hard
#                        failure. Keep it tight: it must stay far below the
#                        N-fold gap a dropped `models=` filter opens (measured at
#                        a 14x overstatement). Note an incomplete model list also
#                        inflates the gap, but that is caught earlier and by
#                        name — see enumerate_models.
#                                                          Default: 0.5
#   CONTEXT_BUDGET_THRESHOLD
#                        Session context size, in tokens, at which a golem hands
#                        off to a fresh session rather than starting new work
#                        (#784). Read by context-budget.sh, which turns it into
#                        an ok/advise/handoff verdict; the advisory band opens at
#                        80% of it.
#                        DERIVED, NOT PICKED (the issue's AC2). Pure token
#                        accounting is monotonic — cycling sooner always wins —
#                        so the sweep only yields a threshold once the
#                        re-derivation cost of a handoff is priced in. Doing that
#                        and sweeping the handoff cost across its whole plausible
#                        range, 175k minimizes WORST-CASE regret (4.1%, vs 6.1%
#                        at 150k and 14.5% at 250k). This supersedes the 250-300k
#                        figure in #784's body, which assumed a 78k floor.
#                        RE-DERIVED on a 1M-era corpus (#1056) and UNCHANGED —
#                        a result, not an omission. The larger window is not an
#                        input to a cost optimum, and R is now MEASURED (R=3,
#                        n=1) rather than swept, which narrows the range whose
#                        blind minimax answer was 250k: over R=1-10 the answer is
#                        150k-175k, and 175k stays within 2.3pp throughout while
#                        150k falls behind it by R=10. Holding 175k also keeps a
#                        71k working band above the raised floor; 150k would give
#                        46k and roughly double the handoff count.
#                        docs/verification/context-threshold-rederivation-1056.md.
#                                                          Default: 175000
#   CONTEXT_BUDGET_FLOOR The measured cost of a session's FIRST request — the
#                        system prompt, tools, and skill preamble a fresh session
#                        re-pays before it does anything (#784). Emitted by
#                        context-budget.sh as context for the verdict: it is what
#                        a handoff costs, so it is what makes cycling too eagerly
#                        a net loss.
#                        RE-MEASURED (#1056) and MOVED, 91k -> 104k. The floor is
#                        BIMODAL BY SESSION SHAPE: main-checkout sessions floor at
#                        ~84.4k, worktree/golem sessions at ~104.4k — a ~24% gap,
#                        reproducible within ~50 tokens per group, caused by the
#                        skill preamble a golem loads and a plain session does
#                        not. The old ~91k sat BETWEEN the clusters, so it was
#                        wrong for both. This constant is deliberately tuned to
#                        the ~104k GOLEM figure, because context-budget.sh exists
#                        to serve golem handoffs; no shape-detection logic is
#                        added, keeping the knob a plain constant. Set the env var
#                        if your sessions floor elsewhere (~84k main checkout).
#                                                          Default: 104000
#
# This file only DEFINES variables (no side effects beyond `export`), so it is
# safe to source from any script.

# Before the defaults: they are exported, so a file read after them would look
# overridden by the environment.
# shellcheck source=./librarian-config-env.sh
case "${BASH_SOURCE[0]}" in
    */*) . "${BASH_SOURCE[0]%/*}/librarian-config-env.sh" || return 4 ;;
    # Sourced by its bare name, from its own directory.
    *) . ./librarian-config-env.sh || return 4 ;;
esac

# Use full paths / the `command` builtin for coreutils throughout these scripts:
# aliases or shell functions can change output format and break parsing.

# Per-issue worktree dir, repo-root-relative.
: "${GOLEM_WORKTREE_DIR:=.worktrees}"

# Golem status cache + feed, repo-root-relative (sits under the worktree dir by
# default so it travels with it).
: "${GOLEM_STATUS_DIR:=${GOLEM_WORKTREE_DIR}/.status}"

# Multi-sink event fan-out (#406, ADR-0001 Decision 2). golem-notify.sh writes
# feed.jsonl ALWAYS and, in addition, POSTs each classified event to every
# http(s):// URL in GOLEM_EVENT_SINKS (space/comma list), best-effort and bounded
# by GOLEM_EVENT_SINK_TIMEOUT so a dead endpoint never wedges the golem. Empty
# default ⇒ feed only, no network — the pre-#406 behavior unchanged. NOTE: the
# hook inlines these two defaults rather than sourcing config.sh (see its header),
# so this block is their documented home; the two stay pinned equivalent by
# tests/validate-golem-notify.sh's test_event_sink_defaults_match_config_sh
# drift guard.
#
# TRUST BOUNDARY: GOLEM_EVENT_SINKS is fully-trusted OPERATOR input — the same
# trust model as PATH for these scripts (see repo_root's PATH-trust note below)
# and the sinks the containers claude-host-event.sh already POSTs to. The event
# payload carries the golem's classified message (which may include in-flight
# permission-request text / file paths), and the hook does NOT restrict the host
# (loopback/link-local/RFC1918/cloud-metadata are all reachable), enforce https,
# or sign the request. So a sink URL is as sensitive as PATH: point it only at an
# endpoint you control. Host allow-listing, https-only, and a shared-secret auth
# header are deliberate NON-goals of this emitter — they belong to the
# orchestrator-side receiver follow-up (#407), not this best-effort fan-out.
: "${GOLEM_EVENT_SINKS:=}"
: "${GOLEM_EVENT_SINK_TIMEOUT:=2}"

# Orchestrator-side event RECEIVER (#407, ADR-0001 Decision 3 — the consumption
# half of the multi-sink bus above). golem-event-listener.{py,sh} is an OPTIONAL
# HTTP listener that receives the events golem-notify.sh POSTs to a
# GOLEM_EVENT_SINKS endpoint and appends each into THIS orchestrator's feed.jsonl,
# so the existing golem-gate-watch.sh --stream Monitor floor surfaces a container
# golem's gate identically to a locally-emitted one. It binds a socket only when
# the operator runs it; absent, the feed + Monitor floor is unchanged (AC2). See
# golem-event-listener.py for the full design and trust notes.
#
# TRUST BOUNDARY: the receiver is the counterpart to the emitter's trust model.
# It binds LOOPBACK (GOLEM_EVENT_LISTEN_ADDR=127.0.0.1) by default, so it is not
# reachable off-host unless the operator deliberately widens the bind address.
# The received message is only ever re-serialized into the feed as a JSON string
# (never interpreted as an instruction/path/shell word) and the body is bounded
# by GOLEM_EVENT_MAX_BODY, so a malformed/oversized POST is rejected without
# writing a feed line or crashing the listener. Host allow-listing beyond the
# loopback default, TLS, and request signing stay deliberate NON-goals of this
# best-effort receiver — the same stance the #406 emitter documented as the
# receiver's concern.
: "${GOLEM_EVENT_LISTEN_ADDR:=127.0.0.1}"
: "${GOLEM_EVENT_LISTEN_PORT:=8787}"
: "${GOLEM_EVENT_MAX_BODY:=65536}"

# Branch naming: issue N -> "<GOLEM_BRANCH_PREFIX><N>".
: "${GOLEM_BRANCH_PREFIX:=feature/issue-}"

# Autonomy level (1-4) baked into a golem's launch line by golem-launch.sh. A
# per-call `--level M` flag overrides this; absent both, the launcher defaults
# to 4. This env fallback carries the operator's chosen level to callers that
# set it in the environment rather than passing the flag.
: "${GOLEM_LEVEL:=4}"

# Model baked into a golem's launch line (both the next-issue and ship-issue
# `claude` calls). Empty default → no `--model` is emitted, so an unset knob
# leaves the launch line byte-identical to the pre-knob behavior and the golem
# inherits the operator/session default. See golem_model_flag below.
: "${GOLEM_MODEL:=}"

# Ref that new worktree branches are created from.
: "${GOLEM_BASE_REF:=origin/main}"

# Gitignored machine-local files a push from inside a worktree needs. The one list
# with a default, so the one that a file's `[]` must be able to empty.
case "$_LIBRARIAN_CONFIG_EMPTY" in
    *" GOLEM_WORKTREE_LOCAL_FILES "*) ;;
    *) : "${GOLEM_WORKTREE_LOCAL_FILES:=.env .claude/settings.local.json}" ;;
esac

# Root under which each worktree gets its own Rust build-artifact directory
# (worktree-new.sh seeds CARGO_TARGET_DIR=<this>/<golem_repo_key>/issue-N, #944;
# worktree-rm.sh removes it, #1117 — keyed by repo for the reason the uv venv
# below is). Points OFF the repo mount on purpose: on the macOS Docker stack the
# repo lives on virtiofs, whose lost inode mappings are what wedge a worktree
# (#936), and every wedged entry in the live remnants was a high-churn
# `target/debug/incremental/*.o`.
#
# A DEFAULT, not an assertion: worktree-new.sh probes this location at runtime
# (present, writable, and not itself on the wedging filesystem) and no-ops when
# it is unsuitable — `/cache` is NOT assumed safe. Measured in the devcontainer:
# both /cache and /workspace report overlayfs, so the probe has to be real.
# Override to relocate it, or to a nonexistent path to disable the seed.
: "${GOLEM_CARGO_CACHE_DIR:=/cache/target}"

# Root under which each worktree of a uv project gets its own Python virtualenv
# (worktree-new.sh seeds UV_PROJECT_ENVIRONMENT=<this>/<golem_repo_key>/issue-N,
# #1091; worktree-rm.sh removes it). Same mount, same reason, different symptom: a uv
# `.venv` holds `lib/` plus the symlink `lib64 -> lib`, and on the
# case-insensitive virtiofs+bindfs stack teardown leaves a phantom `.venv/Lib`
# that readdir lists but rmdir/rename/unlink answer ENOENT (containers#1004).
# Same contract as GOLEM_CARGO_CACHE_DIR: a probed DEFAULT, and a nonexistent
# path disables the seed. Venvs land at <this>/<golem_repo_key>/issue-N — see
# golem_repo_key for why the repo is part of the path.
: "${GOLEM_UV_CACHE_DIR:=/cache/venv}"

# Post-remove hook worktree-rm.sh runs after a successful teardown (#1092), so a
# consumer repo can prune per-checkout artifacts it keeps off the worktree. Empty
# → fall back to <main-checkout>/.golem/post-remove when present, else no hook.
# The timeout (seconds) bounds it; the full contract is worktree-rm.sh's header.
: "${GOLEM_POST_REMOVE_HOOK:=}"
: "${GOLEM_POST_REMOVE_HOOK_TIMEOUT:=300}"

# Bound (seconds) on each rename worktree-rm.sh uses to free a wedged leftover's
# path — its own `mv` to the `.wedged-*` quarantine and the `unwedge-worktree`
# fallback (#1096). A timeout is reported, never read as the path being freed.
: "${GOLEM_RENAME_TIMEOUT:=30}"

# Bound (seconds) on worktree-new.sh's best-effort fetch of GOLEM_BASE_REF's
# remote (#1358). A dead or stalling remote used to hold a dispatch for curl's
# ~75 s connect timeout (or longer). A timeout takes the same best-effort arm as
# a failed fetch: the worktree forks from the local ref, with a stderr note.
: "${GOLEM_BASE_FETCH_TIMEOUT:=30}"

# Liveness/heartbeat (SOFT, advisory — never auto-kills a golem):
# how long a golem may show no progress before it is flagged a possible stall,
# and the poll interval of the liveness stream.
: "${GOLEM_STALL_THRESHOLD:=1200}"
: "${GOLEM_HEARTBEAT_INTERVAL:=60}"
: "${GOLEM_LIVENESS_SUMMARY_INTERVAL:=900}"

# Background-work registry age-out (golem-work.sh, #949). An entry in
# <status_dir>/<golem>.work.jsonl older than this is treated as leaked and
# dropped on read, so a forgotten `finish` can never pin a golem to `working`
# forever — the mirror of the GOLEM_STALL_THRESHOLD bound on a frozen `tool_use`.
#
# DELIBERATELY NOT GOLEM_STALL_THRESHOLD (1200), though the neighbouring
# definition makes reusing it tempting. The two bound different QUESTIONS: the
# stall threshold asks "has this transcript stopped moving?", this asks "could
# this background item still plausibly be running?". Measured background work in
# this repo runs 2.7-8.7 min, and a `git push` running the lefthook pre-push
# suite ~8 min, so 3600 is deliberately generous: a stale `working` is bounded
# and self-healing, whereas too tight an age-out silently restores the false
# `idle` that #890 exists to remove. A dead PID is reaped immediately and does
# not wait for this.
: "${GOLEM_WORK_MAX_AGE:=3600}"

# Merge queue (merge-queue.sh, #1277) — see the header entries. The lock age is
# the ONLY reaper when no live owner pid could be recorded, so it is sized to a
# whole attempt (pre-push suite ~10 min + a ~40 min pipeline, with headroom),
# not to GOLEM_WORK_MAX_AGE's background-item question.
: "${MERGE_QUEUE_MAX_ATTEMPTS:=3}"
: "${MERGE_QUEUE_LOCK_MAX_AGE:=7200}"
: "${MERGE_QUEUE_WAIT:=300}"
: "${MERGE_QUEUE_UNKNOWN_POLLS:=3}"
: "${MERGE_QUEUE_UNKNOWN_SLEEP:=3}"
export MERGE_QUEUE_MAX_ATTEMPTS MERGE_QUEUE_LOCK_MAX_AGE MERGE_QUEUE_WAIT \
    MERGE_QUEUE_UNKNOWN_POLLS MERGE_QUEUE_UNKNOWN_SLEEP

# Orchestrator-brokered gate reverse channel (golem-inbox.sh, #227): the
# per-call ceiling and poll interval of `consume`'s bounded-blocking read. The
# ceiling stays under the Bash tool's 600s per-call limit; the golem re-invokes
# `consume` in a loop on NO-DECISION so the never-time-out rule holds without any
# single call approaching the ceiling.
: "${GOLEM_INBOX_WAIT:=300}"
: "${GOLEM_INBOX_POLL:=3}"

# Mode-drift check (golem-mode-check.sh, #659): the per-golem auto-correct bound
# and the --watch cadence. The attempt bound is the guardrail the issue asks for
# — a golem whose mode will not stick escalates to the operator rather than
# spinning keystrokes forever.
: "${GOLEM_MODE_FIX_ATTEMPTS:=3}"
: "${GOLEM_MODE_CHECK_INTERVAL:=60}"

# Token-cost measurement over the Bifrost gateway (token-report.sh, #781).
# BIFROST_URL deliberately gets NO `:=` default — see its entry in the header
# block above. A guessed default would be a hardcoded hostname (AC5) and the one
# plausible guess (ANTHROPIC_BASE_URL) resolves to the proxy path, which answers
# /api/logs/stats with HTML and HTTP 200. Absence must reach the script as
# absence so it can fail loudly with exit 2.
: "${TOKEN_REPORT_TIMEOUT:=30}"
: "${TOKEN_REPORT_RECONCILE_PCT:=0.5}"

# Session-length bounding (#784) — see the header entries for the derivation.
# context-budget.sh INLINES these same two defaults so it stays runnable
# standalone (it is called directly by skills, not only by scripts that source
# this file); the pair is pinned equivalent by validate-context-budget.sh's drift
# guard, the same arrangement golem-notify.sh's inlined sink defaults use.
: "${CONTEXT_BUDGET_THRESHOLD:=175000}"
: "${CONTEXT_BUDGET_FLOOR:=104000}"

export TOKEN_REPORT_TIMEOUT TOKEN_REPORT_RECONCILE_PCT

# Exported, not merely defined — golem-status.sh reaches context-budget.sh as a
# SUBPROCESS, so an unexported value would stay in the parent shell and the child
# would silently fall back to its own inlined defaults. An operator's override
# would appear to be ignored, with no error.
export CONTEXT_BUDGET_THRESHOLD CONTEXT_BUDGET_FLOOR

export GOLEM_WORKTREE_DIR GOLEM_STATUS_DIR GOLEM_BRANCH_PREFIX GOLEM_LEVEL \
    GOLEM_MODEL GOLEM_BASE_REF GOLEM_WORKTREE_LOCAL_FILES GOLEM_CARGO_CACHE_DIR \
    GOLEM_POST_REMOVE_HOOK GOLEM_POST_REMOVE_HOOK_TIMEOUT GOLEM_RENAME_TIMEOUT \
    GOLEM_BASE_FETCH_TIMEOUT \
    GOLEM_STALL_THRESHOLD \
    GOLEM_HEARTBEAT_INTERVAL GOLEM_LIVENESS_SUMMARY_INTERVAL \
    GOLEM_INBOX_WAIT GOLEM_INBOX_POLL GOLEM_WORK_MAX_AGE \
    GOLEM_MODE_FIX_ATTEMPTS GOLEM_MODE_CHECK_INTERVAL \
    GOLEM_EVENT_SINKS GOLEM_EVENT_SINK_TIMEOUT \
    GOLEM_EVENT_LISTEN_ADDR GOLEM_EVENT_LISTEN_PORT GOLEM_EVENT_MAX_BODY

# golem_repo_key <repo-root> — a stable, per-REPO directory name for state kept
# OUTSIDE the repo under a shared root (the uv venv cache, #1091): the repo's
# basename for legibility plus a cksum of its full path for uniqueness.
#
# WHY the repo is in the path at all: /cache is one mount shared by every repo
# in the container, and issue numbers are per-repo. Keyed by `issue-N` alone,
# two repos each working their issue 42 would SHARE one venv — and since
# worktree-rm.sh rm -rf's it on teardown, finishing one golem would delete the
# other's live environment. Both scripts derive the key from repo_root(), so
# the creator and the remover always agree.
#
# cksum (POSIX, same output shape on GNU and BSD) rather than md5sum/shasum,
# which are each missing on one of the two platforms.
golem_repo_key() {
    local root="$1" sum
    sum="$(command printf '%s' "$root" | command cksum)" || return 1
    sum="${sum%% *}"
    command printf '%s-%s\n' "${root##*/}" "$sum"
}

# golem_join_status_dir <root> — join GOLEM_STATUS_DIR onto a main-checkout root.
# The ONE copy (#1179): every script that sources config.sh and needs the status
# dir calls it (#1188) — golem-work.sh's registry, worktree-rm.sh's teardown, and
# the readers golem-status / gate-watch / inbox / attach / tracks-runbook /
# handoff-relaunch — so the writers and readers cannot disagree about where a
# golem's status files live. hooks/golem-notify.sh is the one inline twin (it must
# not source this file). tests/golem-scripts/30-config-repo-root.sh fails on any
# new hand-built join lacking a `lint-allow-status-dir-join` marker.
#
# THE ONE PLACE THE TWO KNOBS MEET, and therefore the one place worth reading
# carefully (issue #949). GOLEM_STATUS_DIR is documented as repo-root-relative
# and defaults to <GOLEM_WORKTREE_DIR>/.status — but an operator may set it to
# ANY relative path, or to an absolute one, and GOLEM_WORKTREE_DIR may be
# MULTI-SEGMENT (`nested/worktrees`): config.sh promises no single-segment
# restriction, so nothing may assume one.
#
# Two withdrawn attempts at this got it wrong in ways that each produced a
# working golem reported `idle` — the exact symptom #890 exists to remove:
#
#   1. A hardcoded `<worktree>/../.status` sibling, which silently ignores
#      GOLEM_STATUS_DIR entirely. Measured: a custom status dir with an open
#      item classified `idle`.
#   2. Resolving a relative GOLEM_STATUS_DIR against the worktree's
#      GRANDPARENT, which is the root only when GOLEM_WORKTREE_DIR is exactly
#      one segment. Measured with GOLEM_WORKTREE_DIR=nested/worktrees: the root
#      came out one level too deep, the registry read empty, verdict `idle`.
#
# Hence: never count path segments, never assume the default layout. Take the
# root from git (the caller's job) and join. An ABSOLUTE GOLEM_STATUS_DIR passes
# through untouched — joining a root onto it would produce a path that exists
# nowhere, which reads as an empty registry, which reads as idle.
golem_join_status_dir() {
    case "$GOLEM_STATUS_DIR" in
        /*) command echo "$GOLEM_STATUS_DIR" ;;
        *) command echo "$1/$GOLEM_STATUS_DIR" ;; # lint-allow-status-dir-join: the join itself
    esac
}

# ---------------------------------------------------------------------------
# Golem tmux session names (#1357) — THE ONE CONSTRUCTOR.
#
# tmux sessions are global to the host's tmux server; issue numbers are unique
# only per repo. Named `golem-N`, two repos' golem #16 collided: the second
# launch failed `duplicate session`, and — worse — `worktree-rm.sh 16` in one
# repo killed the OTHER repo's live golem (its kill is unconditional, #486).
# So the session is `golem-<repo-key>-<N>`: the root's basename for legibility,
# sanitized for tmux (which rewrites `.` and `:`), plus a hash of the full root
# path, so two clones sharing a basename still differ.
#
# Only the SESSION name is repo-scoped. The golem ID (`GOLEM_ID`, feed ids,
# `.status/golem-N.json`) stays `golem-N`: it is repo-local. Callers that hold
# an id resolve its live session through golem_session_for. An event that LEAVES
# the repo (notify-hook sinks, the event listener's merged feed) is told apart
# by its additive `repo` field instead — golem_repo_id below (#1467).
#
# Legacy `golem-N` sessions (launched before #1357) are recognised for a
# transition window, but only once golem_session_owned proves they are ours.
# tests/lint-tmux-targets.sh (rule 3) fails any hand-built `golem-…` tmux
# target outside a `lint-allow-golem-session-name` line. The NAME is derived in
# pure bash once the root is known (no cksum: the status/gate-watch readers run
# on a stripped PATH, #443), but finding the root is repo_root, i.e. git: a
# caller with no root argument and no git cannot name, resolve or list a golem.
# Each helper then fails (or, listing, warns) rather than guessing `golem-N`.
# ---------------------------------------------------------------------------

# _golem_str_hash <s> — print a 32-bit djb2 hash of <s> in decimal. Pure bash,
# NOT golem_repo_key's cksum: the session name is read by the status and
# gate-watch readers under a stripped PATH (#443), where a missing `cksum` would
# yield no name, list no sessions, and read as "no golems". LC_ALL=C pins the
# byte-wise walk, so every caller hashes a non-ASCII root to the same value.
_golem_str_hash() {
    local LC_ALL=C s="$1" h=5381 i c
    for ((i = 0; i < ${#s}; i++)); do
        printf -v c '%d' "'${s:i:1}"
        h=$(((h * 33 + (c & 255)) & 4294967295))
    done
    command printf '%s\n' "$h"
}

# golem_repo_id [root] — print this repo's cross-repo golem key (#1467):
# `<basename sanitized to [A-Za-z0-9_-]>-<djb2 hash of the root>`. The ONE
# constructor of the key the session name embeds AND every event line carries
# as `repo` (golem-launch.sh exports it as GOLEM_REPO). hooks/golem-notify.sh
# holds the one inline twin (it must not source this file); its parity is pinned
# by tests/golem-notify/70-repo-key.sh. root defaults to repo_root.
golem_repo_id() {
    local root="${1:-}" key
    if [ -z "$root" ]; then
        root="$(repo_root)" || return 1
    fi
    [ -n "$root" ] || return 1
    root="${root%/}"
    key="${root##*/}"
    command printf '%s-%s\n' "${key//[!A-Za-z0-9_-]/_}" "$(_golem_str_hash "$root")"
}

# GOLEM_FEED_JQ_DEFS — jq defs prepended by the two feed readers that key a gate
# by (repo, golem) (#1527): golem-gate-watch.sh's feed_snapshot (which gates are
# BLOCKED) and golem-status.sh's _gate_age_suffix (how old the shown one is).
# Shared so the age is always read off the line that is shown.
#
#   feed_rkey — a line's `repo`, cut to golem_repo_id's alphabet (explode/implode,
#     not gsub: no oniguruma dependency) so a hostile value cannot split the TSV;
#     absent or non-string is "" (repo-less).
#   feed_live($now; $ttl) — a gate-kind line inside the freshness window. A `ts`
#     that is missing or unparsable counts as fresh (#24, #432).
#   feed_pick($r; $now; $ttl) — from ONE golem's lines, the line that decides
#     repo $r. The latest line stamped $r decides. A LATER repo-less line decides
#     only if it is a live gate and the stamped line is not (#1539): it names no
#     repo, and any POST to golem-event-listener.py can produce one, so it may
#     raise a gate but never clear or mask a stamped one. Requiring LIVE, not
#     just gate-kind, stops an old-`ts` repo-less gate from taking over the pair
#     and then ageing out. With no $r-stamped line, the latest repo-less decides.
# shellcheck disable=SC2034,SC2016  # read by the sourcing readers; $names are jq's
GOLEM_FEED_JQ_DEFS='
    def feed_rkey: .repo
        | if type == "string" then
            explode
            | map(select((. >= 48 and . <= 57) or (. >= 65 and . <= 90)
                         or (. >= 97 and . <= 122) or . == 45 or . == 95))
            | implode
          else "" end;
    def feed_live($now; $ttl):
        (.event == "gate" or .event == "blocked" or .event == "escalation" or .event == "dead-end")
        and (if (.ts | type) == "string" and .ts != ""
             then (try (($now - (.ts | fromdateiso8601)) < $ttl) catch true)
             else true end);
    def feed_pick($r; $now; $ttl):
        to_entries
        | (map(select(.value | feed_rkey == $r)) | last) as $s
        | (map(select(.value | feed_rkey == "")) | last) as $l
        | if $s == null then $l
          elif $l != null and $l.key > $s.key
               and ($l.value | feed_live($now; $ttl))
               and ($s.value | feed_live($now; $ttl) | not) then $l
          else $s end
        | .value;
'

# golem_session_name <N> [root] — print this repo's session name for golem N.
# N is an issue number or a named-worktree token; root defaults to repo_root.
golem_session_name() {
    local n="$1" key
    n="${n//[!A-Za-z0-9_-]/_}"
    [ -n "$n" ] || return 1
    key="$(golem_repo_id "${2:-}")" || return 1
    command printf 'golem-%s-%s\n' "$key" "$n" # lint-allow-golem-session-name: the one constructor
}

# _golem_path_at_or_under <path> <base> — 0 when path is base or inside it.
_golem_path_at_or_under() {
    [ -n "$1" ] && [ -n "$2" ] || return 1
    case "$1" in
        "$2" | "$2"/*) return 0 ;;
    esac
    return 1
}

# golem_session_owned <session> <worktree> <root> — does this live session
# belong to <worktree> of the repo at <root>?
#   0  owned: its session_path or pane_current_path is the worktree (or under
#      it), or its @golem_status_dir stamp (#1360) is this repo's status dir
#   1  foreign: a session path was read, and neither path nor stamp matches
#   2  unreadable: no tmux, no such session, or no path could be read
# The PATH decides "foreign"; the stamp can only prove "owned". A stamp naming
# another status dir is not foreign by itself: a peer orchestrator on the same
# repo (#1360) may run with its own GOLEM_STATUS_DIR.
# <worktree> may be root-relative. The worktree may already be deleted (teardown
# kills after the git removal), so paths are compared textually, against both
# the logical and the physical (`pwd -P`) spelling of the root — tmux reports
# pane_current_path physically (/private/tmp on macOS, a resolved symlink).
golem_session_owned() {
    local sess="$1" wt="$2" root="$3" sp pp sd phys rel base
    command -v tmux >/dev/null 2>&1 || return 2
    case "$wt" in
        /*) ;;
        *) wt="$root/$wt" ;;
    esac
    sp="$(tmux display-message -p -t "=$sess:" '#{session_path}' 2>/dev/null)" || sp=""
    pp="$(tmux display-message -p -t "=$sess:" '#{pane_current_path}' 2>/dev/null)" || pp=""
    sd="$(tmux show-options -qv -t "=$sess:" @golem_status_dir 2>/dev/null)" || sd=""
    [ -n "$sd" ] && [ "$sd" = "$(golem_join_status_dir "$root")" ] && return 0
    [ -n "$sp$pp" ] || return 2
    phys="$(cd "$root" 2>/dev/null && pwd -P)" || phys=""
    for base in "$wt" ""; do
        if [ -z "$base" ]; then
            # The physical spelling of the same worktree, when it sits under root.
            case "$wt" in
                "$root"/*) rel="${wt#"$root"/}" ;;
                *) continue ;;
            esac
            [ -n "$phys" ] || continue
            base="$phys/$rel"
        fi
        _golem_path_at_or_under "$sp" "$base" && return 0
        _golem_path_at_or_under "$pp" "$base" && return 0
    done
    return 1
}

# golem_session_for <N|golem-N> [root] — print the LIVE session of this repo's
# golem N: the repo-scoped name when it is live, else a legacy `golem-N` that is
# live AND owned (#1357 transition window), else the repo-scoped name (absent).
# Never prints another repo's legacy session.
golem_session_for() {
    local n="${1#golem-}" root="${2:-}" sess legacy
    if [ -z "$root" ]; then
        root="$(repo_root)" || return 1
    fi
    sess="$(golem_session_name "$n" "$root")" || return 1
    if command -v tmux >/dev/null 2>&1 && ! tmux has-session -t "=$sess" 2>/dev/null; then
        legacy="golem-$n" # lint-allow-golem-session-name: the legacy name, ownership-checked next
        if tmux has-session -t "=$legacy" 2>/dev/null &&
            golem_session_owned "$legacy" "$GOLEM_WORKTREE_DIR/issue-$n" "$root"; then
            sess="$legacy"
        fi
    fi
    command printf '%s\n' "$sess"
}

# golem_list_sessions [root] — the live golems of THIS repo, one golem ID
# (`golem-N`, numeric N) per line: every `golem-<key>-<N>` session, plus each
# legacy `golem-<N>` that golem_session_owned proves is ours. Another repo's
# sessions — scoped or legacy — are never listed.
golem_list_sessions() {
    local root="${1:-}" prefix s n names legacy="" seen=" "
    command -v tmux >/dev/null 2>&1 || return 0
    if [ -z "$root" ]; then
        root="$(repo_root 2>/dev/null)" || root=""
    fi
    if [ -z "$root" ]; then
        # Loud, not empty-and-quiet: listing nothing here reads as "no golems".
        command echo "config.sh: golem_list_sessions cannot resolve the repo root (is git >= 2.31 on PATH?); listing no golem sessions (#1357)" >&2
        return 1
    fi
    prefix="$(golem_session_name 0 "$root")" || return 1
    prefix="${prefix%0}"
    names="$(tmux ls 2>/dev/null)" || return 0
    while IFS= read -r s; do
        s="${s%%:*}"
        case "$s" in
            "$prefix"*)
                n="${s#"$prefix"}"
                case "$n" in '' | *[!0-9]*) continue ;; esac
                case "$seen" in *" $n "*) continue ;; esac
                seen="$seen$n "
                command echo "golem-$n"
                ;;
            golem-*)
                n="${s#golem-}"
                case "$n" in '' | *[!0-9]*) continue ;; esac
                legacy="$legacy $n"
                ;;
        esac
    done <<EOF
$names
EOF
    for n in $legacy; do
        case "$seen" in *" $n "*) continue ;; esac
        # A legacy name is listed only once it is proven ours.
        if golem_session_owned "golem-$n" "$GOLEM_WORKTREE_DIR/issue-$n" "$root"; then
            seen="$seen$n "
            command echo "golem-$n"
        fi
    done
    return 0
}

# golem_model_flag — print ` --model "<GOLEM_MODEL>"` when GOLEM_MODEL is set,
# else nothing. SINGLE SOURCE OF TRUTH for the model-flag shape: golem-launch.sh
# (both the `print`/launch_line and the `launch` tmux string) splices its
# output in after each `claude` token — worktree-new.sh's hint points at
# golem-launch.sh rather than echoing a launch line of its own (#1100). The
# leading space means the fragment slots in cleanly after `claude` while an
# UNSET knob expands to the empty string, leaving the launch line
# byte-identical to the pre-knob behavior (no regression — the invariant
# tests/validate-golem-scripts.sh pins).
#
# QUOTING / INJECTION SAFETY: the emitted ` --model "…"` fragment lands inside a
# DOUBLE-QUOTED word in the string that `tmux new-session` hands to `sh -c`. It is
# quoted for that one shell only: `print`, whose output a second shell reads,
# quotes the whole string again (golem-launch.sh launch_line). A raw value
# containing `"`, backtick, `$`, or `\` would break out of that quoting — e.g.
# GOLEM_MODEL='x"; rm -rf ~; echo "' would inject a command into the golem's
# pane at dispatch. So backslash-escape exactly the four characters that are
# special inside a POSIX double-quoted word — backslash FIRST (so the escapes we
# add next are not themselves re-escaped), then `"`, backtick, `$`. This is
# preferred over an allow-list regex because legitimate model ids include
# bracketed forms (e.g. `claude-opus-4-8[1m]`) that a naive allow-list would
# reject, while `[`/`]` are NOT special inside double quotes and pass through
# untouched. `${v//old/new}` pattern substitution is bash-3.2 clean (NOT the
# banned `${v,,}`/`${v^^}` case-conversion — see tests/lint-shell-portability.sh).
# Pure POSIX otherwise (`command printf`, `[ -n ]`, plain function).
golem_model_flag() {
    local esc
    if [ -n "${GOLEM_MODEL:-}" ]; then
        esc=$GOLEM_MODEL
        esc=${esc//\\/\\\\}
        esc=${esc//\"/\\\"}
        esc=${esc//\`/\\\`}
        esc=${esc//\$/\\\$}
        command printf ' --model "%s"' "$esc"
    fi
}

# GIT_ENV_SCRUB_VARS — git's hook-exported environment variables that
# _repo_root_git (below) and the worktree-new/-rm callers scrub before running
# git, so a tainted env forwarded from a git hook cannot pin git at an OUTER repo
# (#279 / #328 / #355). SINGLE SOURCE OF TRUTH: all three scrub sites reference
# this one list (via _git_env_scrub_names below), so a future addition lands in
# ONE place instead of needing a lockstep edit across three files where a missed
# copy silently reopens the vulnerability class (#356).
#
# The set spans three redirect classes:
#   1. PATH redirect (#279/#328) — GIT_DIR / GIT_COMMON_DIR / GIT_WORK_TREE and
#      the object/index/prefix vars pin git at an outer repo directly (the
#      original 7-name set; see the assignment below for the exact members).
#   2. CONFIG injection (#355) — GIT_CONFIG_COUNT (with its indexed
#      GIT_CONFIG_KEY_<n>/GIT_CONFIG_VALUE_<n> pairs, scrubbed dynamically by
#      _git_env_scrub_names — they are not fixed names), GIT_CONFIG_PARAMETERS
#      (the shell-quoted single-var encoding of the SAME key=value injection —
#      a fixed name, so it lives in the static list), and
#      GIT_CONFIG_GLOBAL/SYSTEM/NOSYSTEM inject or swap config (e.g.
#      core.worktree, url.<base>.insteadOf) that redirects where a mutation lands
#      WITHOUT touching GIT_DIR.
#   3. DISCOVERY availability (#355) — GIT_CEILING_DIRECTORIES /
#      GIT_DISCOVERY_ACROSS_FILESYSTEM can make discovery FAIL, an availability
#      regression on a golem host whose hook sets them.
#
# A space-separated string, NOT `declare -A` (bash-3.2 clean per
# tests/lint-shell-portability.sh). Deliberately a PLAIN assignment, not an
# env-overridable `: "${GIT_ENV_SCRUB_VARS:=…}"` default — the scrub set is a
# security invariant, and letting the environment shrink or empty it would defeat
# the very taint it defends against. The two consumption forms differ (`unset
# $list` word-split vs `env -u <v> …`), so only the NAME LIST is shared, expanded
# differently at each site.
GIT_ENV_SCRUB_VARS="GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM"

# _git_env_scrub_names — the EFFECTIVE scrub name list: the static
# GIT_ENV_SCRUB_VARS plus any dynamically-indexed GIT_CONFIG_KEY_<n> /
# GIT_CONFIG_VALUE_<n> pairs currently present in the environment. git reads
# those pairs when GIT_CONFIG_COUNT is set (#355), but the count — hence the
# index range — is dynamic, so they can't be fixed entries in GIT_ENV_SCRUB_VARS;
# they must be enumerated at scrub time. `${!prefix@}` prefix expansion is
# bash-3.2 available (NOT a bash-4 construct — see tests/lint-shell-portability.sh)
# and expands to nothing under `set -u` when no var matches, so the `for` is safe
# even with no pairs present. All three scrub sites word-split this helper's
# output, so the static list AND the dynamic pairs are scrubbed identically and
# defined in exactly one place.
_git_env_scrub_names() {
    command printf '%s' "$GIT_ENV_SCRUB_VARS"
    local _n
    for _n in ${!GIT_CONFIG_KEY_@} ${!GIT_CONFIG_VALUE_@}; do
        command printf ' %s' "$_n"
    done
}

# _repo_root_git — run `git "$@"` with git's hook-exported environment scrubbed,
# safe even when a GIT_* var is READONLY (`declare -rx GIT_DIR=…`), which a bare
# `unset` cannot clear (issue #328 — the readonly gap #279's plain unset left
# open). MUST be called inside a command-substitution subshell so the scrub stays
# contained and never leaks back to the caller (the whole point of #279).
#
# Try plain `unset` first: it needs no PATH lookup, so the common path stays
# dependency-free and the PATH-stripped test harness (repo_root resolved with
# only `git` on PATH, #278) keeps working. On a readonly GIT_* var `unset` FAILS,
# so fall back to `env -u`, which UNEXPORTS the vars for the git child regardless
# of the readonly attribute — `repo_root()` then still resolves the real root
# rather than the tainted one. `env` (and git) are PATH-resolved (`env` /
# the child `git`), matching #278's no-hardcoded-/usr/bin rule; env is reached
# ONLY on the readonly path, never in the common case.
#
# Both arms consume the shared scrub name list via _git_env_scrub_names (#356 /
# #355): the `unset` arm word-splits it directly; the `env -u` arm builds one
# `-u <name>` pair per member (the readonly-attribute-independent form), so the
# effective scrub set is identical and defined in exactly one place — including
# the dynamic GIT_CONFIG_KEY_<n>/GIT_CONFIG_VALUE_<n> pairs the helper enumerates.
_repo_root_git() {
    local _names _u _v
    _names="$(_git_env_scrub_names)"
    # shellcheck disable=SC2086  # intentional word-split: unset each scrub var by name
    if unset $_names 2>/dev/null; then
        command git "$@"
    else
        _u=""
        for _v in $_names; do
            _u="$_u -u $_v"
        done
        # shellcheck disable=SC2086  # intentional word-split of the built -u <name> pairs
        command env $_u git "$@"
    fi
}

# _git_path_answer_ok <answer> — 0 when <answer>, the output of one
# `rev-parse --path-format=absolute <probe>`, is usable; 1 plus an actionable
# stderr line when it came from a git that lacks the option (#1551). rev-parse
# ECHOES an option it does not know and still exits 0, so on git < 2.31 the
# answer is `--path-format=absolute`, then the real (possibly relative) answer on
# a second line. Status alone therefore cannot catch it. Empty is ok: it means
# "not a repo" / "not a submodule", which each caller judges itself. Pure bash, so
# it holds under the stripped PATH the gate-watch readers run with.
_git_path_answer_ok() {
    case "$1" in
        --path-format* | *$'\n'*)
            command echo "git too old: 'git rev-parse --path-format' is unsupported (needs git >= 2.31); cannot resolve the repo root" >&2
            return 1
            ;;
    esac
    return 0
}

# golem_root_of_common_dir <common-dir> — print the root of the repo whose
# ABSOLUTE git common dir this is (#1585). The ONE copy of the rule; its inline
# twins are hooks/golem-notify.sh and golem-event-listener.py, which source
# nothing. tests/golem-scripts/32-config-bare-root.sh pins this copy, and each
# twin's own suite pins its parity.
#   <dir>/.git, or a <dir>/.git file or link that leads to it (hub/.bare): <dir>
#   <super>/.git/modules/<name>: its parent, the key _local_repo_keys expects
#   anything else: the common dir ITSELF. A bare repo has no checkout, and its
#     parent is shared: srv/a.git and srv/b.git both answered `srv`, which is not
#     even a repo, so worktree-new.sh failed there or used an enclosing one. A
#     --separate-git-dir checkout lands here too: its git dir does not name it.
# Structural, never core.bare: a linked worktree can rewrite that. Pure bash (the
# gate-watch readers run on a stripped PATH, #443).
golem_root_of_common_dir() {
    local common="$1" parent link=""
    parent="${common%/*}"
    case "$common" in
        */.git | */.git/modules/*) ;;
        *)
            if [ -f "$parent/.git" ]; then
                IFS= read -r link <"$parent/.git" || true
                link="${link#gitdir: }"
                link="${link%$'\r'}" # git accepts a CRLF .git file
                case "$link" in
                    /*) ;;
                    *) link="$parent/$link" ;;
                esac
            elif [ -d "$parent/.git" ]; then
                link="$parent/.git"
            fi
            [ -n "$link" ] && [ "$link" -ef "$common" ] || parent="$common"
            ;;
    esac
    # "/.git" strips to the empty string, where GNU dirname answers "/".
    command printf '%s\n' "${parent:-/}"
}

# repo_root — print the main checkout's root directory, or a bare repo's own.
#
# `git rev-parse --show-toplevel` ABORTS in a bare repository (the worktree-host
# layout the golem flow runs on). Resolve the root from the git COMMON dir
# instead (golem_root_of_common_dir) — cwd- and bare-independent, and
# from inside a worktree it still returns the MAIN root (worktrees share the
# common dir), which is what the scripts want.
#
# Prints the absolute root on stdout and returns 0; prints nothing and returns 1
# when not inside a git repository, or when git is too old to answer (#1551).
repo_root() {
    local super_root common_dir why
    # Submodule case: when these scripts run from inside a git SUBMODULE working
    # tree (the golem flow vendored into a consuming repo as a submodule),
    # --git-common-dir below resolves to <superproject>/.git/modules/<name>, so
    # the common-dir logic would return <superproject>/.git/modules — a
    # git-internal path — and `git worktree add` would land worktrees under
    # .git/modules/.worktrees/issue-N instead of <superproject>/.worktrees/issue-N
    # (issue #324, migrated from containers#637). Prefer the superproject
    # working-tree root, which `git rev-parse --show-superproject-working-tree`
    # prints ONLY when inside a submodule (empty otherwise) — so it is both the
    # detector and the correct value; an empty result falls through to the
    # common-dir resolution below (normal repos + bare-repo worktree hosts,
    # unchanged). Same env scrub as the common-dir probe (#279 hook-safety): a
    # tainted GIT_DIR/GIT_COMMON_DIR must not pin the resolved root to an outer
    # repo. Scrub lives in this probe's own subshell, keeping config.sh
    # side-effect-free at source time (see the file header).
    super_root="$(
        _repo_root_git rev-parse --path-format=absolute --show-superproject-working-tree 2>/dev/null || true
    )"
    _git_path_answer_ok "$super_root" || return 1
    if [ -n "$super_root" ]; then
        # --path-format=absolute should guarantee absolute, but stay defensive
        # (mirrors the common-dir arm below).
        case "$super_root" in
            /*) ;;
            *) super_root="$(command pwd)/$super_root" ;;
        esac
        command echo "$super_root"
        return 0
    fi

    # Resolve git via PATH (`command git`), not a hardcoded /usr/bin/git — on a
    # host where git lives elsewhere (minimal container, NixOS, Homebrew-first
    # macOS) the absolute path exits 127, gets swallowed by `|| true`, and this
    # would silently return empty, tripping every caller's "not a repo" branch
    # inside a valid repo (issue #278, sibling of #228/#241).
    # NOTE: git is PATH-resolved here, so repo_root() trusts the first `git` on
    # PATH. seed-worktree-trust.sh anchors its under-root check to this value
    # (#21), so a caller that prepends a malicious `git` to PATH could spoof the
    # root — an accepted trade-off matching worktree-new.sh (#228/#241); these
    # scripts assume an operator-controlled PATH.
    #
    # Scrub git's hook-exported environment for THIS rev-parse (via
    # _repo_root_git). When repo_root() is invoked from inside a git hook (or a
    # wrapper forwarding a tainted env), GIT_DIR / GIT_COMMON_DIR / … would
    # otherwise pin `--git-common-dir` to an OUTER repo, so repo_root() would
    # RETURN the wrong root — redirecting seed-worktree-trust.sh's #21 under-root
    # trust guard, whose only git use is this return value (issue #279). The scrub
    # lives in the rev-parse's own command-substitution subshell so it scrubs
    # exactly where it matters and never leaks back to the caller's environment,
    # keeping config.sh side-effect-free at source time (see the file header).
    # _repo_root_git also closes the readonly-GIT_DIR gap #279's plain unset left
    # open (a `declare -rx GIT_DIR` taint), falling back to `env -u` (issue #328).
    #
    # SCOPE: this hardens repo_root()'s RETURN VALUE only. A caller that issues
    # its OWN direct git commands after repo_root() (e.g. worktree-new.sh's
    # `git worktree add`, worktree-rm.sh's `git branch -D`) runs them in its own
    # process environment; those callers now scrub it process-wide right after
    # sourcing config.sh (issue #328), so a tainted GIT_DIR can no longer redirect
    # their mutations to an outer repo.
    common_dir="$(
        _repo_root_git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true
    )"
    _git_path_answer_ok "$common_dir" || return 1
    if [ -z "$common_dir" ]; then
        # The probes above hide git's stderr, so ask again for the reason. A repo git
        # REFUSES to read (safe.bareRepository=explicit, dubious ownership) is not
        # "not a repository", and saying so sends the reader the wrong way (#1608).
        why="$(LC_ALL=C _repo_root_git rev-parse --git-dir 2>&1 >/dev/null || true)"
        case "$why" in
            '' | *"not a git repository"*) command echo "repo-root: not inside a git repository" >&2 ;;
            *) command printf 'repo-root: %s\n' "$why" >&2 ;;
        esac
        return 1
    fi
    # --path-format=absolute should guarantee absolute, but stay defensive.
    case "$common_dir" in
        /*) ;;
        *) common_dir="$(command pwd)/$common_dir" ;;
    esac
    golem_root_of_common_dir "$common_dir"
}

# golem_enter_root — cd to the repo root, so a loop outlives the directory it was
# started from: git answers nothing in a deleted cwd, and a watch started from a
# golem's worktree went blind when that worktree was torn down (#1671). For the
# long-running watches only, once, before the loop.
# Moves ONLY when git at the root names the same common dir. In a submodule the
# root is the superproject, whose session prefix and repo keys differ; a bare repo
# under safe.bareRepository=explicit cannot be read from its root at all. There it
# stays put, and the sweep's own cannot-list report covers a later deletion.
golem_enter_root() {
    local root here there probe="rev-parse --path-format=absolute --git-common-dir"
    root="$(repo_root 2>/dev/null)" || return 0
    # shellcheck disable=SC2086  # intentional word-split of the constant probe
    here="$(_repo_root_git $probe 2>/dev/null)" || return 0
    # shellcheck disable=SC2086
    there="$(cd "$root" 2>/dev/null && _repo_root_git $probe 2>/dev/null)" || return 0
    [ -n "$here" ] && [ "$here" -ef "$there" ] || return 0
    cd "$root" 2>/dev/null || return 0
}

# git_answers_path_format — 0 unless the git on PATH lacks `--path-format`; then 1
# plus _git_path_answer_ok's stderr line. Tells apart repo_root's two failures
# (#1551): "not a repo", where a caller may have a sane fallback, and "git too
# old", where the cwd may well be inside a repo and any fallback is a guess.
git_answers_path_format() {
    _git_path_answer_ok "$(
        _repo_root_git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true
    )"
}

# repo_root_or_cwd — repo_root, falling back to the cwd OUTSIDE a repo only. On a
# git too old to answer it fails like repo_root: from a repo subdirectory the cwd
# is a wrong root that looks right (#1551).
repo_root_or_cwd() {
    repo_root && return 0
    git_answers_path_format 2>/dev/null || return 1
    command pwd
}
