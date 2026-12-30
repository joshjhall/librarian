#!/usr/bin/env bash
# golem-gate-watch.sh — proactive gate-watch for the orchestrate golem flow.
#
# The orchestrate live session monitors golem PRs but has no PROACTIVE signal
# for a golem parked at a permission gate (the `git push` / `gh pr create` /
# `gh pr merge` `ask` rules, or a plan-gate `ExitPlanMode` prompt). Golems wait,
# silently, until the operator happens to run golem-status.sh — which defeats
# the supervised-auto model (the gates ARE the supervision). This helper turns
# the pull check into a push signal: it emits one line per FRESH gate, so the
# harness `Monitor` tool can notify the operator the moment a golem blocks.
#
# Two CO-EQUAL channels, each catching what the other misses:
#
#   feed  — `<GOLEM_STATUS_DIR>/feed.jsonl`, written by the Notification hook
#           (golem-notify.sh) and classified `gate` vs `idle` vs `escalation` vs
#           `dead-end`. TTY-free, works for ALL golems incl. headless/container,
#           carries golem-id attribution. A plan-gate `ExitPlanMode` shows only as
#           a generic `gate` here; a mid-flight `escalation` (issue #176) and a
#           `dead-end` (issue #180) surface in the same BLOCKED set but are
#           labelled distinctly ("escalation — …" / "dead-end — …").
#   panes — `tmux capture-pane` on live `golem-*` sessions, matched against the
#           modal PROMPT OVERLAY ("Do you want to proceed?" / the ExitPlanMode
#           plan prompt / an AskUserQuestion escalation fork's `enter to select`
#           footer — #257). The "capture-pane is blank until exit" caveat applies
#           to scrolling WORK OUTPUT, not the prompt overlay, which renders over
#           the alt-screen and is reliably scrapeable — and is the better
#           catcher of plan-gate prompts. A fork is the last-resort match (after
#           plan-gate and generic-gate) and is emitted as a distinct
#           "escalation — …" line so the operator knows it carries options. A
#           MULTI-QUESTION form (#467) is a strictly more specific fork and is
#           matched just BEFORE it, emitting a line that names the keystroke
#           rule that widget needs (forward-order, never a digit). Live
#           worktree golems only.
#
# Output (one line per fresh gate): "<golem-id>\t<message>"
#
# Liveness channel (issue #38) — the third, ORTHOGONAL signal. Gate-watch is
# edge-triggered on permission prompts; a golem in a long uninterrupted phase
# (background review harness, a multi-minute test run, a big implementation
# burst) emits NO prompts, so a healthy-but-quiet golem is indistinguishable
# from a hung one. The liveness sweep turns "absence of a gate" into a positive
# heartbeat: per live/cached golem it derives a cheap progress proxy (the newest
# mtime among its worktree index/dir and status-cache file) and classifies it
#   "golem-N alive (process up, last activity Ns ago)" (mtime within
#     GOLEM_STALL_THRESHOLD), or
#   "golem-N: possible stall — no progress for Nm" (older).
# The mtime heartbeat proves only that the PROCESS/worktree is live, NOT that
# work is happening — right after launch those mtimes are fresh even if the
# session errored on line 1 and went idle at its prompt (issue #229). So the
# sweep tries two stronger reads before the mtime proxy, in order:
#   1. pane (tmux) — when a live golem-* pane is scrapeable, `pane_liveness_class`
#      reads "alive, working" from the `esc to interrupt` run-spinner in the
#      footer, "⚠ died — API error" on the #446 death signature (an `API Error`
#      4xx/5xx in the scrollback with no spinner — a golem whose process died on a
#      transient/terminal API error and parked at its prompt looking exactly like
#      a finished turn), or "⚠ idle at prompt" on an error/idle signature. The
#      match is anchored to the pane's FOOTER region (the last GOLEM_PANE_FOOTER_LINES
#      lines, where the spinner/input-box/footer chrome renders) rather than the
#      whole scrollback, so a golem cat-ing/grepping a file whose text happens to
#      contain those trigger phrases — this very script does — does not self-trip
#      the classifier (issue #246).
#   2. transcript (issue #248) — when the pane read does not classify (a
#      headless / CI / container-only golem the host tmux CANNOT see, or an
#      indeterminate pane), `golem-transcript-liveness.sh` reads the same
#      working/idle/errored signal from the golem's on-disk Claude Code transcript
#      (`message.stop_reason` / `isApiErrorMessage` on its top-level assistant
#      records — structured fields, so immune by construction to the scrollback
#      self-trip the pane tier had to footer-anchor around). This extends the #229
#      idle/errored detection to the headless population the pane tier misses.
#      That tier ALSO reads the background-work registry (`golem-work.sh`, #949),
#      which is why it can return a `background` class: a turn that ended while a
#      registered item is still open is WORKING, not idle at prompt. The registry
#      lives in the shared status dir rather than inside a container, so this is
#      the one signal that reaches a Mode-3 golem.
# Both stronger reads are best-effort — a golem with no host-visible pane, no
# host-readable transcript, AND nothing registered (e.g. an unregistered Mode-3
# container golem) falls back to the reworded mtime heartbeat.
# A golem currently sitting at a fresh feed gate is reported as gated, NOT
# stalled (the two are distinct — a gate is expected supervision; a stall is
# the suspect case). This is a SOFT, advisory signal: it never kills, blocks, or
# fails a golem — it only tells the operator which ones to actually look at.
#
# Modes:
#   --once         (default) feed snapshot: current fresh gates, then exit 0
#   --stream                 feed poll loop: emit on TRANSITION into a fresh
#                            gate (dedupe standing gates), until killed
#   --once-panes             pane snapshot: live golem-* sessions at a prompt
#                            gate, died on an API error (#446), OR turn-ended/idle
#                            at their prompt (#447)
#   --stream-panes           pane poll loop: emit on transition, until killed
#   --stream[-panes] --emit-existing
#                            as above, but EMIT the gates already open at
#                            startup once instead of priming them silently
#                            (#1090). Use it whenever an orchestrator (re)arms
#                            the watch — the quiet default would hide a golem
#                            already waiting; it suits only a human restart.
#   --once-liveness          liveness snapshot: per-golem heartbeat/stall, exit 0
#   --stream-liveness        liveness poll loop: emit on a per-golem class change
#                            (working→idle, alive→stall, →gated), deduped like the
#                            gate channels, plus a slow aggregate "N alive …"
#                            summary every GOLEM_LIVENESS_SUMMARY_INTERVAL; polls
#                            every GOLEM_HEARTBEAT_INTERVAL, until killed (#489)
#   --all (any position)     ownership scope (#1360). By default every mode shows
#                            only the golems THIS orchestrator owns plus legacy
#                            ones whose owner is unknown, each of those marked
#                            ` [owner: unknown]`; --all shows the whole host and
#                            tags every golem line ` [owner: <id>]`. A caller
#                            with no orchestrator identity (a human at a plain
#                            terminal) sees the whole host, unmarked. Rule:
#                            skills/orchestrate/ownership-protocol.md.
#
# Tunables (env; see config.sh for worktree/status-dir tunables):
#   GOLEM_BLOCK_TTL          feed gate freshness window, seconds (default 3600)
#   GOLEM_WATCH_INTERVAL     poll interval for --stream*, seconds (default 5)
#   GOLEM_STALL_THRESHOLD    liveness stall window, seconds (default 1200)
#   GOLEM_HEARTBEAT_INTERVAL liveness poll interval, seconds (default 60)
#   GOLEM_IDLE_ACTIVITY_WINDOW
#                            no "idle at prompt" while the golem's transcript or
#                            git index moved within this many seconds (default
#                            120; 0 disables the gate) (#1203)
#   GOLEM_LIVENESS_SUMMARY_INTERVAL
#                            --stream-liveness aggregate-summary cadence, seconds
#                            (default 900; 0 disables the summary) (#489)
#   GOLEM_PANE_FOOTER_LINES  pane footer window for pane_liveness_class +
#                            pane_is_fork, lines (default 8)
#   GOLEM_PANE_ERROR_LINES   pane scrollback window for pane_is_api_error's #446
#                            death read, lines (default 40)
#   GOLEM_PANE_SCROLLBACK_LINES
#                            scrollback DEPTH captured for the multi-question
#                            form's glyph scan ONLY, lines (default 100) (#1010)
#
# Never blocks a golem and never hangs on a missing feed/tmux: errors are
# swallowed and a snapshot mode always exits 0. The `--stream*` loops carry NO
# "zero golems remain -> stop" exit: a transient zero-golem window (the handoff
# beat where one golem's session is killed and the next is created) never
# terminates the watch; it stops only when the operator/harness kills it.
set -uo pipefail

# --- Portable tool resolution (#443) ----------------------------------------
# This script runs under a potentially stripped/hermetic PATH (its liveness /
# --watch paths are tested with PATH reduced to a few stubs), so `command <tool>`
# would fail to find an external core utility there — yet a hardcoded /usr/bin/<tool>
# is wrong on macOS. `_bin <tool>` honors PATH first (the `command -v` builtin
# needs no external binary), then falls back to scanning the standard bin dirs so
# it still resolves under a stripped PATH, then yields the bare name. Candidates
# are bare DIRECTORIES, not /usr/bin/<tool> literals, so the #443 lint does not
# flag them. Defined before SCRIPT_DIR so even that resolution is portable.
_BIN_CANDIDATE_DIRS="/usr/bin /bin /usr/local/bin /opt/homebrew/bin /sbin /usr/sbin"
_bin() {
    _br="$(command -v "$1" 2>/dev/null || true)"
    if [ -z "$_br" ]; then
        for _bd in $_BIN_CANDIDATE_DIRS; do
            [ -x "$_bd/$1" ] && {
                _br="$_bd/$1"
                break
            }
        done
    fi
    printf '%s' "${_br:-$1}"
}
DATE="$(_bin date)"
DIRNAME="$(_bin dirname)"
GREP="$(_bin grep)"
# shellcheck disable=SC2034  # read by the sourced classifiers fragment (#1109)
HEAD="$(_bin head)"
SLEEP="$(_bin sleep)"
SORT="$(_bin sort)"
STAT="$(_bin stat)"
TAIL="$(_bin tail)"
TR="$(_bin tr)"

SCRIPT_DIR="$(cd "$("$DIRNAME" "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./config.sh
. "$SCRIPT_DIR/config.sh" || {
    return 2 2>/dev/null || exit 2
}
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"
# shellcheck source=./golem-owner.sh
. "$SCRIPT_DIR/golem-owner.sh"
# shellcheck source=./transcript-dir.sh
. "$SCRIPT_DIR/transcript-dir.sh" || {
    command echo "golem-gate-watch: cannot load $SCRIPT_DIR/transcript-dir.sh" >&2
    return 2 2>/dev/null || exit 2
}

# Ownership scope (#1360): 0 = the default view (mine + owner-unknown), 1 = the
# whole host (--all). Top level so a SOURCED unit test sees the default.
OWNER_ALL=0

# The drive block at the bottom is wrapped in a main-guard so SOURCING this
# script (the unit tests do, to call _fmt_age / pane_is_* / emit_transitions
# directly) defines only the functions and never runs the snapshot loop or its
# `exit` calls. When the script is EXECUTED, `${BASH_SOURCE[0]}` equals `$0`, the
# guard fires, and behavior is byte-for-byte identical to before it was added.
# These tunables stay at top level (assigned whether sourced or executed) so a
# sourced helper that reads `$ttl` still sees its default — harmless and cheap.
ttl="${GOLEM_BLOCK_TTL:-3600}"
interval="${GOLEM_WATCH_INTERVAL:-5}"
stall_threshold="${GOLEM_STALL_THRESHOLD:-1200}"
idle_activity_window="${GOLEM_IDLE_ACTIVITY_WINDOW:-120}"
heartbeat_interval="${GOLEM_HEARTBEAT_INTERVAL:-60}"
# Coerce a non-numeric GOLEM_HEARTBEAT_INTERVAL (a plausible typo like "15m") back
# to the default: it feeds the --stream-liveness cadence arithmetic below, and a
# bare alphabetic token in `$(( ))` aborts the whole watch under `set -u` (#489
# review). Fail-soft to 60, consistent with this script's "errors are swallowed,
# never fail a golem" contract and summary_due's own numeric guard.
case "$heartbeat_interval" in
    '' | *[!0-9]*) heartbeat_interval=60 ;;
esac
# Cadence of the slow aggregate liveness summary on --stream-liveness (issue
# #489), seconds; 0 disables it. The per-golem heartbeat is now transition-
# deduped, so this one-line-per-fleet summary is the only periodic positive
# "watch is alive" signal — paced far slower than the poll interval.
summary_interval="${GOLEM_LIVENESS_SUMMARY_INTERVAL:-900}"
pane_footer_lines="${GOLEM_PANE_FOOTER_LINES:-8}"
# Window for the #446 API-error death read. The `API Error` line sits a few lines
# ABOVE the prompt (the issue used `capture-pane -S -40`), outside the 8-line
# footer the gate/turn-end matchers anchor to — so pane_is_api_error scans a wider
# tail. Separate tunable so widening it does not loosen the footer matchers.
# shellcheck disable=SC2034  # read by the sourced classifiers fragment (#1109)
pane_error_lines="${GOLEM_PANE_ERROR_LINES:-40}"
# Scrollback DEPTH for the multi-question form's glyph scan (#1010), and ONLY
# that scan — every other matcher keeps reading the shared VISIBLE capture. A
# form whose option text overflows the pane scrolls its tab bar off the TOP,
# outside any window a tail can reach, so this one matcher takes its own wider
# `capture-pane -S` read (see pane_is_multi_question_form).
#
# MEASURED, NOT GUESSED. Across 152 live captures reproducing the miss (a real
# two-question modal in a 24-row pane, #1010) the tab bar sat at depth 43 from
# the bottom — in every one, no other value. 100 therefore covers a modal about
# twice that tall with margin.
#
# DELIBERATELY NOT $pane_error_lines. Reusing that knob would couple two
# unrelated windows, so a future change to the API-error read would silently
# retune form detection. It is also too small on the numbers above: 40 < 43, so
# the measured bar falls outside it. Separate tunable, separate concern — the
# same reasoning that gave pane_error_lines its own knob apart from
# pane_footer_lines.
pane_scrollback_lines="${GOLEM_PANE_SCROLLBACK_LINES:-100}"
# Validated like heartbeat_interval above, and for a sharper reason: this value is
# concatenated into the `-S -$n` argument, so a non-numeric or `-`-leading setting
# builds a malformed token (`--5`, `-abc`) that tmux rejects. The rejection is
# caught and degrades to the visible-pane fallback — fail-open, never
# fail-invented — but SILENTLY, so a mistyped knob looks like the widened window
# simply "not working" and the form goes back to being missed. Snap a bad value
# back to the default instead.
#
# `0` is treated as invalid rather than as "disable the widening", matching every
# other numeric knob in this file (heartbeat_interval and the four guards below
# all reject it). Measured: tmux accepts `-S -0` and returns just the visible
# pane, so a 0 setting would silently restore the #1010 bug — an operator who
# wants the narrow behavior back is better served by a loud default than by a
# value that reads as "off" and looks identical to a typo.
case "$pane_scrollback_lines" in
    '' | *[!0-9]* | 0) pane_scrollback_lines=100 ;;
esac

# The turn-end/idle-at-prompt push message (#447). Defined once here because two
# functions couple on it: panes_snapshot() emits it, and confirm_turn_end()
# recognizes it to apply the two-consecutive-poll debounce (below). A top-level
# assignment so a SOURCED unit test sees it before calling either function.
TURN_END_MSG="⚠ idle at prompt — turn ended, awaiting input (check pane)"
# Liveness line for a golem whose pane/transcript reads idle but whose transcript
# or git index moved within GOLEM_IDLE_ACTIVITY_WINDOW (#1203). No age in the
# text, so liveness_stabilize does not re-emit it every tick; the `alive` prefix
# makes liveness_summary count it as alive.
RECENT_ACTIVITY_MSG="alive (turn ended, recent activity)"

# Suggestion annotation (#977), appended to an idle line when the golem's prompt
# is showing an autocomplete SUGGESTION rather than queued input. An ANNOTATION,
# never a class: a golem showing a suggestion is still idle — the suggestion is
# inert chrome, not work — so the liveness/turn-end verdict is unchanged and the
# #447/#517 idle semantics are not re-litigated. Appended only on `suggestion`,
# so every other class leaves the line byte-identical to before.
#
# Defined at top level (like TURN_END_MSG, and for the same reason) because three
# functions couple on it: panes_snapshot() and liveness_snapshot() append it, and
# liveness_stabilize() strips it back off for transition dedup.
SUGGESTION_ANNOT=" · suggestion shown (inert, not queued input)"

# pane_suggestion_suffix <session> — $SUGGESTION_ANNOT when that golem's prompt is
# showing a suggestion, else the empty string. Wraps the classifier so both idle
# call sites annotate identically and neither has to know the class vocabulary.
#
# NOT ATOMIC with the idle verdict it annotates, and deliberately so. The callers
# classify idle from an earlier flagless capture; this issues its own `-e` read a
# moment later, so the pane can change in between — annotating a suggestion that
# has just cleared, or missing one that just appeared. That is acceptable ONLY
# because the annotation is advisory: it never changes the idle verdict, gates
# nothing, and is explicitly not clearance to send (monitor-protocol.md). A
# single `-e` capture shared with the other matchers would close the race but put
# escape sequences into the text every footer matcher reads, loosening the #246/
# #452 anchoring they depend on — a real correctness risk traded for a cosmetic
# one. Do not "fix" this by switching the shared capture; if atomicity is ever
# needed, strip SGR locally from one `-e` read and feed the matchers that.
pane_suggestion_suffix() {
    case "$(pane_prompt_line_class "$1")" in
        suggestion) command printf '%s' "$SUGGESTION_ANNOT" ;;
    esac
}

# The multi-question-form push message (#467). It states the KEYSTROKE RULE
# rather than just the gate class, because the observed operator error was
# applying the single-question reflex (`1 Enter`) to a widget where, on 2.1.358, it
# answers TWO questions (older versions: nothing, or the wrong one) — and where the
# review screen will submit a partially-answered form. Forward-order + never-a-digit are the two constraints
# that keep a broker out of that failure, so the label carries them: it is the
# one place the correction reliably reaches the operator, and it says what to do
# rather than merely what happened. (The full protocol, including the
# cancel-then-relay fallback for revising an earlier answer, is
# orchestrate/monitor-protocol.md § "A multi-question form is brokered
# differently".) Defined beside TURN_END_MSG so a SOURCED unit test sees it.
MULTI_Q_MSG="escalation (multi-question form) — forward-order only, never a digit"

# The API-error death push message (#446). A golem whose `claude` process died on
# a transient API error (429/5xx) or a terminal one (auth/quota) goes idle at the
# `⏵⏵ auto mode on` prompt — byte-identical to a finished turn — with no feed
# event, gate, or signal, so it reads as idle-complete and an orchestrator either
# tears it down (losing durable work) or parks it forever. panes_snapshot() reads
# the pane scrollback (the ONLY ground-truth signal — a dead process can't emit
# its own feed line) and emits this instead. The `%s` is filled with a
# retriable/terminal classification so an orchestrator can auto-resume a transient
# death vs escalate a terminal one.
DIED_MSG_PREFIX="⚠ died — API error"
# panes_snapshot's row for a listed golem whose repo-scoped tmux session cannot
# be derived (#1357): its gate state is unknown, so say so instead of omitting it.
UNRESOLVED_SESS_MSG="tmux session unresolvable — gate state unknown (repo root?)"

# The row a sweep emits when it could not look (#1671): silence on stdout reads as
# "nothing waiting". Its id is the watch's own, not a golem's, so the ownership
# filter passes it verbatim, emit_transitions prints it even while priming, and
# liveness_summary does not count it.
WATCH_ID="gate-watch"
BLIND_MSG="cannot list golem sessions (repo root unresolvable; was the start directory deleted?) — gates may be missing from this report"
_blind_row() {
    command printf '%s\t%s\n' "$WATCH_ID" "$BLIND_MSG"
}

# Resolve the MAIN checkout's status dir (the feed lives there even when invoked
# from a worktree). repo_root (from config.sh) is bare-repo-safe.
resolve_status_dir() {
    local root
    root="$(repo_root 2>/dev/null || true)"
    [ -z "$root" ] && return 1
    golem_join_status_dir "$root"
}

# ---------------------------------------------------------------------------
# Feed channel
# ---------------------------------------------------------------------------
# Print the current fresh-gate set from the feed, one "<golem>\t<message>" line
# each. A golem is gated only when its MOST-RECENT feed line is a `gate` (or
# legacy `blocked`, a mid-flight `escalation`, or a `dead-end`) within the
# freshness window — identical semantics to the golem-status.sh BLOCKED list
# (kept in lockstep so the two never drift). An `escalation` line is labelled
# "escalation — <message>" and a `dead-end` line "dead-end — <message>" so the
# reader can tell a judgement call (and the L4-blocking dead-end) apart from a
# routine permission gate.
#
# The orphan sentinel `golem-?` is dropped BEFORE the event/TTL predicate (issue
# #323): golem-notify.sh stamps a feed line `golem-?` when the Notification fires
# from a session with no GOLEM_ID, no AGENT_ID, and no worktree root (the
# orchestrator's own session, a plain `claude` in the main checkout). No real
# golem ever carries that id, so no future `idle` supersedes it, and a no-`ts`
# line bypasses the TTL by design (#24) — so an orphan `golem-?` gate would stay
# BLOCKED forever. It is never actionable anyway (`golem-?` has no golem-attach
# target), so it is never surfaced as a block.
#
# A CONTAINER golem is deliberately NOT covered by this drop (#744): since
# golem-notify.sh grew an `$AGENT_ID` rung, such a session keys the feed on its
# own `agentNN` rather than falling through to `golem-?`. That is the point of
# the rung — an `agentNN` gate is a REAL block that must surface under its own
# row, so it is screened by the liveness cross-check (`golem_has_live_trace`)
# like any other golem, not silently discarded here. A future reader wondering
# why an `agentNN` gate is not dropped should start there, not at this predicate.
# Requires jq; a no-op (no output, success) when jq or the feed is absent.
feed_snapshot() {
    local feed="$1"
    [ -f "$feed" ] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    # A no-`ts` (or empty-`ts`) line bypasses the TTL and counts as fresh — by
    # design, honoring legacy lines written before the timestamp convention
    # (`else true`). Guarding the type/emptiness first is load-bearing: feeding
    # null/"" to `fromdateiso8601` aborts jq with a non-zero exit, the `2>/dev/null`
    # swallows it, and the snapshot returns EMPTY — silently dropping every gated
    # golem (issue #24). The TTL bypass is bounded: only the line that
    # DECIDES a (repo, golem) pair is kept, so a later `idle`/`gate` for that pair
    # supersedes a stale no-`ts` entry. For a repo-stamped gate that takes a later
    # line stamped with the SAME repo (feed_pick below, #1539); a repo-less one
    # leaves it surfaced until it scrolls out of the 200-line tail.
    #
    # The type/emptiness guard screens null/"" but NOT a non-empty string that
    # fails `fromdateiso8601`'s strict `%Y-%m-%dT%H:%M:%SZ` parse (e.g. a truncated
    # or garbage `ts` from a partial write / an untrusted external POST). That
    # parse abort is program-wide — one malformed line blanks the ENTIRE snapshot
    # for EVERY golem, not just its own (the exact #24 blast radius the empty guard
    # was meant to close, re-entered through a different door). So wrap the parse in
    # `try … catch true`: a line whose `ts` cannot be parsed degrades to the same
    # TTL-bypass "fresh" fallback as a no-`ts` line — surfaced, and localized to
    # itself — instead of aborting the whole jq program (#432).
    # `override` lines (#1360: a cross-owner write, logged by golem-owner.sh)
    # are an audit trail, not a state change — dropped BEFORE the latest-wins
    # pick, or an override on a gated golem would hide its pending gate.
    #
    # Keyed by (repo, golem), not golem alone (#1527): `golem-N` is unique only
    # per repo (#1467), so in a listener-merged feed repo B's `resolved` must not
    # clear repo A's golem-16 gate. Within one golem's lines, each distinct `repo`
    # is decided by config.sh's feed_pick: a repo-stamped `resolved` still clears
    # an older repo-less (legacy) gate, but a repo-less line never clears a
    # repo-stamped gate (#1539). A golem with no repo'd lines at all reduces to
    # the old `map(.[-1])` exactly.
    #
    # The id column stays the bare `golem-N` for this checkout's own repo (and
    # for repo-less lines), so local output is unchanged; another repo's golem is
    # `golem-N@<repo>`. With no local key every repo'd line is qualified —
    # failing toward keeping two golems apart. Consumers that probe this repo's
    # own state (owner, inbox) strip the qualifier: _bare_golem. The live-trace
    # filter does so only for a key it can prove is local (#1538,
    # feed_snapshot_live).
    local local_repo
    local_repo="$(golem_repo_id 2>/dev/null)" || local_repo=""
    "$TAIL" -n 200 "$feed" 2>/dev/null |
        jq -rs --argjson ttl "$ttl" --arg local "$local_repo" "$GOLEM_FEED_JQ_DEFS"'
            (now) as $now
            | map(select(.event != "override"))
            | group_by(.golem)
            | map(. as $g
                  | ([$g[] | feed_rkey | select(. != "")] | unique) as $rs
                  | if ($rs | length) == 0 then [$g[-1] | . + {_id: .golem}]
                    else [$rs[] as $r
                          | ($g | feed_pick($r; $now; $ttl))
                          | . + {_id: (if $r != $local then "\(.golem)@\($r)" else .golem end)}]
                    end)
            | add // []
            | map(select(.golem != "golem-?"))
            | map(select(feed_live($now; $ttl)))
            | .[]
            | (.message // "awaiting decision") as $m
            | if .event == "dead-end" then "\(._id)\tdead-end — \($m)"
              elif .event == "escalation" then "\(._id)\tescalation — \($m)"
              else "\(._id)\t\($m)" end
          ' 2>/dev/null |
        "$SORT" -u
}

# golem_has_live_trace <golem-id> — true when ANY on-disk/tmux trace of the golem
# still exists: its live tmux session (golem_session_for), an `issue-N` worktree dir, or a
# `golem-N.json` / `issue-N.json` status-cache file. Defense-in-depth for #446's
# ghost bug: a golem torn down WITHOUT worktree-rm.sh (killed by hand, or a stale
# pre-existing feed line) emits no terminal `reaped` line, so its last `gate`
# stays its most-recent feed entry and renders BLOCKED for the whole
# GOLEM_BLOCK_TTL window even though nothing of it remains. The primary fix is the
# `reaped` line worktree-rm.sh emits (superseding the gate); this reader-side
# check covers the teardown paths that emit no line.
#
# The probes mirror liveness_snapshot's own union-of-sources (tmux ls + status
# cache glob + worktree dir), so the two liveness reads stay consistent. The
# predicate is a conservative OR: a golem with a cache file but no host-visible
# tmux session (a headless/container golem) still has a trace and is KEPT — its
# gate may be real. Only a golem with ZERO traces is dropped. bash-3.2 clean.
# Requires the golem id already normalized to `golem-N`; extracts N internally.
golem_has_live_trace() {
    local golem="$1" n status_dir root tsess
    # 1. Live tmux session — this repo's session for the id (golem_session_for,
    #    #1357; the session name is repo-scoped, no longer the id itself). An
    #    unresolvable name skips the probe rather than asking tmux about "=".
    tsess="$(golem_session_for "$golem" 2>/dev/null)" || tsess=""
    if [ -n "$tsess" ] && command -v tmux >/dev/null 2>&1 &&
        tmux has-session -t "=$tsess" 2>/dev/null; then
        return 0
    fi
    # With no root none of the probes below can find a trace, so finding none proves
    # nothing: keep the gate (#1671).
    root="$(repo_root 2>/dev/null)" || return 0
    status_dir="$(resolve_status_dir 2>/dev/null || true)"
    # 2. Status-cache file keyed by the full golem id (`golem-N.json`) — the real
    #    cache naming, and the trace a headless/container golem carries with no
    #    host-visible tmux session. Keyed by the whole id so it is id-shape-agnostic.
    if [ -n "$status_dir" ]; then
        [ -e "$status_dir/$golem.json" ] && return 0
    fi
    # 3. Numeric-derived probes: the `issue-N.json` cache alias and the on-disk
    #    worktree dir. Only a well-formed `golem-N` has these; a non-numeric id
    #    (e.g. the `golem-?` sentinel, already dropped upstream in feed_snapshot)
    #    has no further trace to probe and falls through to no-trace.
    n="${golem#golem-}"
    case "$n" in
        '' | *[!0-9]*) return 1 ;;
    esac
    if [ -n "$status_dir" ]; then
        [ -e "$status_dir/issue-$n.json" ] && return 0
    fi
    if [ -d "$root/$GOLEM_WORKTREE_DIR/issue-$n" ]; then
        return 0
    fi
    return 1
}

# _bare_golem <id> — the repo-local `golem-N` of a feed_snapshot id, dropping a
# `@<repo>` qualifier (#1527). For probes of THIS repo's own state.
_bare_golem() {
    command printf '%s\n' "${1%%@*}"
}

# _local_repo_keys — print every repo key this checkout's own golems can stamp
# on a feed line, one per line (#1538). Two derivations exist:
#   1. golem_repo_id (repo_root-based) — what golem-launch.sh exports as
#      GOLEM_REPO, and what feed_snapshot compares against to print a bare id.
#   2. The hook's inline fallback (hooks/golem-notify.sh): golem_repo_id of
#      golem_root_of_common_dir. In a plain or bare repo it equals (1); inside a
#      submodule it is `<super>/.git/modules`, so a solo golem there stamps a
#      key that prints QUALIFIED although the golem is ours.
# Either may be absent (no git, no root, a git too old for --path-format, whose
# echoed option would otherwise be hashed into a bogus key, #1551); an empty
# output means no key is provably local, and feed_snapshot_live then surfaces
# every qualified gate.
_local_repo_keys() {
    local common
    golem_repo_id 2>/dev/null || true
    common="$(_repo_root_git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
    [ -n "$common" ] || return 0
    _git_path_answer_ok "$common" 2>/dev/null || return 0
    golem_repo_id "$(golem_root_of_common_dir "$common")" 2>/dev/null || true
}

# feed_snapshot_live <feed> — feed_snapshot filtered through golem_has_live_trace,
# so a gated golem with no on-disk/tmux trace left (a ghost, #446) is dropped from
# the BLOCKED set. This is the form the `--once` / `--stream` drive paths use
# (and, through the `--once` delegation, golem-status.sh's BLOCKED list) so the
# ghost filter applies wherever a golem is surfaced as blocked. feed_snapshot
# itself stays PURE (unfiltered) so the unit tests can assert the raw feed
# semantics (TTL, event-kind, orphan-drop) in isolation without standing up a
# worktree/session for every fixture golem.
#
# The trace probe reads THIS checkout's tmux/worktree/cache, so it can only judge
# a golem that is ours (#1538). A bare id is ours by construction. A qualified
# `golem-N@<r>` is ours only when <r> is one of _local_repo_keys (a diverged but
# local stamp — keeps the ghost filter); any other key names a golem whose traces
# live in a checkout we cannot see, and probing this repo's same-numbered golem
# would hide a real gate (no local golem-N) or keep a ghost (a live one). Such a
# gate is surfaced unfiltered — failing toward showing it, including when no
# local key resolves at all. A foreign ghost stays bounded by GOLEM_BLOCK_TTL and
# by the `reaped` line its own repo emits into the merged feed.
feed_snapshot_live() {
    local feed="$1" g msg keys
    keys=" $(_local_repo_keys | "$TR" '\n' ' ')"
    feed_snapshot "$feed" |
        while IFS=$'\t' read -r g msg; do
            [ -n "$g" ] || continue
            case "$g" in
                *@*)
                    case "$keys" in
                        *" ${g#*@} "*) ;;
                        *)
                            command printf '%s\t%s\n' "$g" "$msg"
                            continue
                            ;;
                    esac
                    ;;
            esac
            if golem_has_live_trace "$(_bare_golem "$g")"; then
                command printf '%s\t%s\n' "$g" "$msg"
            fi
        done
}

# stream_feed_snapshot <feed> — what --once and each --stream poll emit: the live feed gates in
# view, plus the blind row when the root no longer resolves. The feed may then be
# gone with the repo, and an unreadable feed otherwise reads as "no gates" (#1671).
stream_feed_snapshot() {
    repo_root >/dev/null 2>&1 || _blind_row
    [ -z "$1" ] || feed_snapshot_live "$1" | owner_scope
}

# --- portable string→string map (bash 3.2 has no `declare -A`) --------------
# Backs emit_transitions' cross-call state without bash-4 associative arrays, so
# this script runs under macOS's stock bash 3.2. The map is a newline-separated
# string of "<key>\t<value>" records; keys (golem ids) carry no tab/newline and
# values (gate messages) carry no newline. Linear scan is ample for the handful
# of golems ever tracked at once. See CLAUDE.md § Key conventions (runtime policy).
_map_get() { # _map_get <map> <key> -> value on stdout (empty when absent)
    local map="$1" key="$2" k v
    while IFS=$'\t' read -r k v; do
        [ "$k" = "$key" ] && {
            command printf '%s' "$v"
            return 0
        }
    done <<<"$map"
    return 0
}

_map_set() { # _map_set <map> <key> <value> -> new map on stdout (upsert)
    local map="$1" key="$2" val="$3" k v found=0 out=""
    while IFS=$'\t' read -r k v; do
        [ -z "$k" ] && continue
        if [ "$k" = "$key" ]; then
            out="${out}${key}"$'\t'"${val}"$'\n'
            found=1
        else
            out="${out}${k}"$'\t'"${v}"$'\n'
        fi
    done <<<"$map"
    [ "$found" -eq 1 ] || out="${out}${key}"$'\t'"${val}"$'\n'
    command printf '%s' "$out"
}

# _set_has <space-delimited-set> <token> — membership test, boundary-safe.
_set_has() {
    case " ${1} " in
        *" ${2} "*) return 0 ;;
    esac
    return 1
}

# Emit only on TRANSITION into a fresh gate. Tracks the last-emitted message per
# golem in the flat-string map above: a standing gate (same golem, same message)
# is suppressed; a golem that clears (drops out of the snapshot) is forgotten so
# a later re-gate fires again; a changed message re-emits. `prime=1` records the
# current state WITHOUT emitting (so --stream does not dump pre-existing gates as
# if they were new on startup); --emit-existing passes prime=0 instead (#1090).
LAST_EMIT=""
emit_transitions() {
    local snapshot="$1" prime="${2:-0}"
    local seen=" " golem msg prev key
    while IFS=$'\t' read -r golem msg; do
        [ -z "$golem" ] && continue
        seen="${seen}${golem} "
        # #977: dedup on the message with the VOLATILE suggestion annotation
        # stripped, but print the message in full. The annotation appears and
        # vanishes on its own while a golem sits equally idle, so keying on it
        # would read each flicker as a fresh transition and re-push a standing
        # idle line — the notification spam this function exists to suppress.
        #
        # Stripping HERE rather than in the caller is what makes it hold on BOTH
        # channels: --stream-liveness passes through liveness_stabilize (which
        # strips before this point, so this is a no-op there), while
        # --stream-panes feeds CONFIRMED_SNAPSHOT in directly and would otherwise
        # keep the annotation in the key. The first attempt at this fix stripped
        # only inside confirm_turn_end's debounce comparison and re-attached the
        # annotation before emitting — which fixed the debounce but left the
        # dedup keyed on the flicker, so the operator still got a repeat push on
        # every toggle. Measured, then fixed here.
        key="${msg%"$SUGGESTION_ANNOT"}"
        prev="$(_map_get "$LAST_EMIT" "$golem")"
        if [ "$prev" != "$key" ]; then
            LAST_EMIT="$(_map_set "$LAST_EMIT" "$golem" "$key")"
            if [ "$prime" != "1" ] || [ "$golem" = "$WATCH_ID" ]; then
                command printf '%s\t%s\n' "$golem" "$msg"
            fi
        fi
    done <<<"$snapshot"
    # Forget golems no longer gated, so a future re-gate is a fresh transition:
    # keep only records whose key is in this snapshot's `seen` set.
    local k v newmap=""
    while IFS=$'\t' read -r k v; do
        [ -z "$k" ] && continue
        if _set_has "$seen" "$k"; then
            newmap="${newmap}${k}"$'\t'"${v}"$'\n'
        fi
    done <<<"$LAST_EMIT"
    LAST_EMIT="$newmap"
}

# ---------------------------------------------------------------------------
# Pane channel
# ---------------------------------------------------------------------------
# The pane classifiers (pane_is_* / pane_prompt_line_class / pane_api_error_class
# and their consts) live in a sourced fragment (#1109). Sourced HERE, where they
# used to sit, so load order is unchanged. A failed load must be LOUD: a silent
# miss leaves the matchers undefined, and a sourcing caller such as
# golem-handoff-relaunch.sh's pane_has_gate would then read "no gate" — the
# unsafe direction — instead of taking its refuse-on-load-failure path.
# shellcheck source=./golem-gate-watch-classifiers.sh
. "$SCRIPT_DIR/golem-gate-watch-classifiers.sh" || {
    command echo "golem-gate-watch: cannot load $SCRIPT_DIR/golem-gate-watch-classifiers.sh" >&2
    return 2 2>/dev/null || exit 2
}
# The prompt-line classifier (pane_prompt_line_class and its readers) is a second
# fragment (#1502). Its load order is explicit: AFTER the classifiers, which
# define the PROMPT_GLYPH / PROMPT_NBSP it reads. Same loud failure, same reason.
# shellcheck source=./golem-gate-watch-prompt-line.sh
. "$SCRIPT_DIR/golem-gate-watch-prompt-line.sh" || {
    command echo "golem-gate-watch: cannot load $SCRIPT_DIR/golem-gate-watch-prompt-line.sh" >&2
    return 2 2>/dev/null || exit 2
}

# ---------------------------------------------------------------------------
# Ownership scope (#1360)
# ---------------------------------------------------------------------------
# owner_sessions — the live golem-N ids in this caller's view, one per line.
# golem-owner.sh's owner_list_sessions: its enumerator is config.sh's pure-bash
# golem_list_sessions (#1357), so it needs no external grep that a stripped PATH
# (this script's documented operating envelope, #443) could fail to resolve, and
# it lists only THIS repo's golems. These are golem IDS; a tmux read maps each to
# its repo-scoped session through golem_session_for.
owner_sessions() {
    owner_list_sessions "$OWNER_ALL"
}

# owner_scope — stdin->stdout filter over "<id>\t<message>" snapshot lines. A
# `golem-N` line outside the caller's view is dropped; one inside it is tagged:
# under --all with ` [owner: <id>]`, by default only when the owner is unknown
# (` [owner: unknown]`, so a legacy golem is visibly not-known-mine). A line for
# a golem I own, or any line when I have no identity (a human, who sees the
# whole host), passes byte-identical. Ids that are not `golem-N` — the `golem-?`
# orphan sentinel, a container's `agentNN`, an `issue-N` alias, the
# `liveness-summary` line — have no tmux owner to look up and pass verbatim.
# Applied once at the drive layer, AFTER the debounce/stabilize passes, so the
# tag never reaches a matcher that keys on a message suffix.
owner_scope() {
    local g msg o me
    me="$(owner_self)"
    while IFS=$'\t' read -r g msg; do
        [ -n "$g" ] || continue
        # A repo-qualified `golem-N@<repo>` (#1527) falls in the first arm and
        # passes verbatim, like an agentNN id: its owner lives in another repo's
        # tmux/cache, so a lookup here would judge it by this checkout's
        # same-numbered golem and could hide a real gate.
        case "$g" in
            golem- | golem-*[!0-9]*) ;;
            golem-*)
                owner_visible "$g" "$OWNER_ALL" || continue
                if [ "$OWNER_ALL" = 1 ]; then
                    msg="$msg [owner: $(owner_of "$g")]"
                elif [ -n "$me" ]; then
                    o="$(owner_of "$g")"
                    [ "$o" = unknown ] && msg="$msg [owner: unknown]"
                fi
                ;;
        esac
        command printf '%s\t%s\n' "$g" "$msg"
    done
    return 0
}

# Print the current set of live golem-* sessions sitting at a prompt overlay,
# one "<golem>\t<message>" line each. No-op (success) when tmux is absent.
#
# Dispatch order is load-bearing: plan-gate → permission-gate → multi-question
# form → escalation fork → turn-end. Each modal matcher is checked before
# pane_is_turn_end so a real overlay is classified as itself, never downgraded to
# the last-resort idle read (a modal prompt still renders the `auto mode on`
# footer underneath it). This is the same precedence discipline the fork branch
# already relies on.
#
# The multi-question form (#467) sits immediately BEFORE the fork for that same
# reason, and the order is the whole point of the branch: a form paints the fork's
# selection footer too, so with the two swapped pane_is_fork would match
# first and every form would be labelled a plain "escalation" — sending the
# operator to the single-question brokers that resolve it WRONG (a partial
# submit). A unit rc check cannot catch that regression; the end-to-end dispatch
# test in tests/gate-watch/30-helpers-and-modes.sh is what pins it.
panes_snapshot() {
    command -v tmux >/dev/null 2>&1 || return 0
    local sessions sess tsess pane root
    if ! sessions="$(owner_sessions)"; then
        _blind_row
        return 0
    fi
    [ -z "$sessions" ] && return 0
    # Empty root just disables the #1203 activity gate (fail open to the alert).
    root="$(repo_root 2>/dev/null || true)"
    for sess in $sessions; do
        # $sess is a golem ID (it labels the line); every tmux read goes to its
        # repo-scoped session, $tsess (#1357).
        # An unresolvable session is reported, never skipped: a silent skip
        # would read as "no gate" for a golem that may be holding one.
        tsess="$(golem_session_for "$sess" "$root" 2>/dev/null)" || tsess=""
        if [ -z "$tsess" ]; then
            command printf '%s\t%s\n' "$sess" "$UNRESOLVED_SESS_MSG"
            continue
        fi
        pane="$(tmux capture-pane -p -t "=$tsess:" 2>/dev/null || true)"
        [ -z "$pane" ] && continue
        if pane_is_plan_gate "$pane"; then
            command printf '%s\t%s\n' "$sess" "plan gate — ExitPlanMode awaiting approval"
        elif pane_is_gate "$pane"; then
            command printf '%s\t%s\n' "$sess" "permission gate — awaiting decision"
        elif pane_is_multi_question_form "$pane" "$tsess"; then
            command printf '%s\t%s\n' "$sess" "$MULTI_Q_MSG"
        elif pane_is_fork "$pane"; then
            command printf '%s\t%s\n' "$sess" "escalation — awaiting decision (carries options)"
        elif pane_is_api_error "$pane"; then
            # BEFORE pane_is_turn_end: a died-on-API-error pane also paints the bare
            # turn-end footer, so the more-specific death read must win (#446).
            command printf '%s\t%s: %s (check pane)\n' \
                "$sess" "$DIED_MSG_PREFIX" "$(pane_api_error_class "$pane")"
        elif pane_is_turn_end "$pane" && ! pane_registry_has_work "${sess#golem-}" &&
            ! _golem_recent_activity "${sess#golem-}" "$root"; then
            # #1097: registered background work suppresses the idle line whatever
            # the footer shows, exactly as pane_pending_own_work does. #1203: so
            # does recent transcript/index activity — a golem visibly writing is
            # not idle, whatever chrome its footer has grown this release.
            # #977: annotate when the prompt is showing a suggestion, so the
            # operator is not left reading it as something someone queued.
            command printf '%s\t%s%s\n' "$sess" "$TURN_END_MSG" \
                "$(pane_suggestion_suffix "$tsess")"
        fi
    done
}

# Two-consecutive-poll confirmation for the turn-end/idle-at-prompt signal (#447).
# The raw panes_snapshot() emits $TURN_END_MSG the instant a golem's footer looks
# idle. A golem momentarily BETWEEN turns — one response finished, the next
# instruction/tool-result not yet rendered — can paint exactly that footer for a
# single --stream-panes tick, which would push a false "idle at prompt". The issue
# asks for the signal to be "confirmed across two consecutive polls to avoid firing
# on a normal turn boundary", so this filter suppresses a turn-end line on the
# FIRST poll it appears and passes it only once the SAME golem is still turn-ended
# on the NEXT poll. Every other line (plan/permission/fork gate) passes through
# untouched — those are modal overlays that do not flicker between turns.
#
# State is the space-delimited set PENDING_TURN_END (golems seen idle last poll but
# not yet confirmed), threaded like emit_transitions' LAST_EMIT: a bash-3.2-clean
# module global (no `declare -A`). A golem that clears (drops out of the snapshot,
# or its line changes to a real gate) is dropped from the pending set, so a later
# re-idle re-confirms from scratch.
#
# CRITICAL: like emit_transitions, this MUST run in the caller's shell (not a
# `$(...)` subshell) or its PENDING_TURN_END mutation is discarded and the debounce
# never confirms. So it does NOT print — it takes the snapshot as $1 and writes the
# filtered snapshot to the global CONFIRMED_SNAPSHOT, mutating PENDING_TURN_END in
# place. The caller reads CONFIRMED_SNAPSHOT and hands it to emit_transitions.
PENDING_TURN_END=" "
CONFIRMED_SNAPSHOT=""
confirm_turn_end() {
    local snapshot="$1"
    local nextpending=" " out="" golem msg base annot
    while IFS=$'\t' read -r golem msg; do
        [ -z "$golem" ] && continue
        # #977: split the VOLATILE suggestion annotation off before the turn-end
        # comparison, and re-attach it to whatever is emitted. The debounce keys
        # on an EXACT $TURN_END_MSG match, so an annotated idle line would fail
        # that test and fall through the `else` arm — emitted on the FIRST poll,
        # skipping the very #447 confirmation this function exists to apply, and
        # dropping the golem from $nextpending so a suggestion that then clears
        # re-suppresses the standing idle line for an extra poll.
        #
        # SCOPE: this split governs the DEBOUNCE only. The annotation is
        # re-attached to whatever is emitted, so the operator still sees it — and
        # the separate problem of a flicker re-triggering the downstream dedup is
        # handled in emit_transitions, which strips the annotation from its KEY.
        # Both are needed and neither substitutes for the other; an earlier
        # version of this comment claimed this split alone matched
        # liveness_stabilize's protection, which it does not.
        base="$msg"
        annot=""
        case "$msg" in
            *"$SUGGESTION_ANNOT")
                base="${msg%"$SUGGESTION_ANNOT"}"
                annot="$SUGGESTION_ANNOT"
                ;;
        esac
        msg="$base"
        if [ "$msg" = "$TURN_END_MSG" ]; then
            if _set_has "$PENDING_TURN_END" "$golem"; then
                # Confirmed: idle on two consecutive polls — pass it through and KEEP
                # pending so it is not re-suppressed while the stall persists (dedup
                # of the standing line is emit_transitions' job downstream).
                out="${out}${golem}"$'\t'"${msg}${annot}"$'\n'
                _set_has "$nextpending" "$golem" || nextpending="${nextpending}${golem} "
            else
                # First idle poll for this golem: hold it back, mark pending.
                nextpending="${nextpending}${golem} "
            fi
        else
            # A non-turn-end line (real gate) passes straight through, carrying
            # its annotation if it had one.
            out="${out}${golem}"$'\t'"${msg}${annot}"$'\n'
        fi
    done <<<"$snapshot"
    PENDING_TURN_END="$nextpending"
    CONFIRMED_SNAPSHOT="$out"
}

# Classify a captured pane for the liveness sweep (issue #229). Unlike the
# gate matchers above (which detect a modal permission/plan OVERLAY), this reads
# the ordinary session surface to tell "actually working" from "idle/errored at
# the prompt" — the distinction the mtime heartbeat cannot make.
#   "working" — the `esc to interrupt` run-spinner hint is in the footer; the
#               reliable positive "a command is executing right now" marker.
#   "died"    — the #446 API-error death signature (`API Error` + a 4xx/5xx code)
#               in the scrollback with no run-spinner: the `claude` process died
#               on a transient (429/5xx) or terminal (auth/quota) API error and is
#               parked at its prompt looking exactly like a finished turn. Checked
#               before the plain idle arms so it is not downgraded to `idle`.
#   "idle"    — an error/idle signature: the exact #229 `Unknown command`
#               failure, or the bare `auto mode on` footer (the `⏵⏵ auto mode on`
#               chrome) with no spinner above it (orchestrate golems always run
#               auto mode, so that footer with no spinner means the session is
#               parked at its prompt).
#   ""        — indeterminate (e.g. a transient mid-render capture); the caller
#               falls back to the mtime heartbeat.
# Matching is ANCHORED to the FOOTER region — only the last $pane_footer_lines
# lines of the capture, where the spinner/input-box/footer chrome renders — NOT
# the whole scrollback. Anchoring is what makes the classifier robust against a
# golem whose scrolled conversation/code happens to contain a trigger phrase:
# this very script's comments carry `esc to interrupt`, `Unknown command`, and
# `auto mode on`, and a golem reading them would otherwise self-trip the match
# (fail-loud a false idle, or fail-open a false working that suppresses #229
# detection). See issue #246. The `auto mode on` idle footer additionally
# requires its `⏵⏵` box-drawing glyph, so a bare-words mention that lands in the
# window still stays indeterminate. The spinner is checked FIRST so it wins even
# when the `auto mode on` footer is also painted (a working golem still shows the
# footer). Prints the class.
pane_liveness_class() {
    local footer
    # An open 2.1.358 prompt is indeterminate, as it was when none of the arms below
    # matched. Its text (a question, a command) could contain any phrase they read,
    # and make a golem parked on a human look busy or dead (#1792).
    if pane_has_open_prompt "$1"; then
        command echo ""
        return 0
    fi
    footer="$("$TAIL" -n "$pane_footer_lines" <<<"$1")"
    case "$footer" in
        *"esc to interrupt"*)
            command echo "working"
            return 0
            ;;
    esac
    # #446 death read BEFORE the plain idle arms: a died-on-API-error pane also
    # paints the bare `auto mode on` footer, so without this it would classify as a
    # plain `idle` and mask the death. pane_is_api_error carries its own
    # spinner-in-footer guard (redundant with the `working` return above, kept for
    # standalone correctness).
    if pane_is_api_error "$1"; then
        command echo "died"
        return 0
    fi
    case "$footer" in
        *"Unknown command"*)
            command echo "idle"
            return 0
            ;;
    esac
    # #517: a golem parked on its OWN background monitors / a running dynamic
    # workflow / the review harness paints the bare `⏵⏵ auto mode on` footer with no
    # spinner — identical to a real idle — but is alive with a queued next action.
    # Return "" (indeterminate) so the caller falls through to the mtime heartbeat,
    # which reports it advancing, instead of a false `idle`. Checked before the
    # auto-mode-on arm; the same guard the push channel (pane_is_turn_end) uses, so
    # both idle reads stay consistent. (The `Unknown command` #229 error arm above
    # is a genuine idle-at-error, NOT an own-work park, so it is not guarded.)
    if pane_pending_own_work "$1"; then
        command echo ""
        return 0
    fi
    case "$footer" in
        *"⏵⏵"*"auto mode on"*)
            command echo "idle"
            return 0
            ;;
    esac
    command echo ""
}

# ---------------------------------------------------------------------------
# Liveness channel (issue #38)
# ---------------------------------------------------------------------------
# mtime of a path in epoch seconds, or empty if it does not exist / can't stat.
# GNU `stat -c %Y` and BSD `stat -f %m` differ; try GNU first, then BSD. All
# failures are swallowed (advisory signal — never fail a golem over a stat).
_mtime_epoch() {
    local path="$1" m=""
    [ -e "$path" ] || return 0
    m="$("$STAT" -c %Y "$path" 2>/dev/null || "$STAT" -f %m "$path" 2>/dev/null || true)"
    case "$m" in
        '' | *[!0-9]*) return 0 ;;
        *) command echo "$m" ;;
    esac
}

# Newest mtime (epoch seconds) among a golem's cheap progress proxies: its
# status-cache JSON, and its worktree's git index + working-tree dir. The index
# is touched by every git operation (add/commit/checkout); the dir mtime moves
# when top-level entries change; the status JSON is rewritten as the golem
# advances phases. We deliberately do NOT walk the whole tree (too costly per
# tick). Prints the max epoch, or empty when nothing is found.
_golem_last_activity() {
    local n="$1" root="$2" status_dir="$3"
    local candidates=(
        "$status_dir/golem-$n.json"
        "$status_dir/issue-$n.json"
        "$root/$GOLEM_WORKTREE_DIR/issue-$n"
        "$root/$GOLEM_WORKTREE_DIR/issue-$n/.git"
        "$root/$GOLEM_WORKTREE_DIR/issue-$n/.git/index"
    )
    local p m best=""
    for p in "${candidates[@]}"; do
        m="$(_mtime_epoch "$p")"
        [ -z "$m" ] && continue
        if [ -z "$best" ] || [ "$m" -gt "$best" ]; then
            best="$m"
        fi
    done
    [ -n "$best" ] && command echo "$best"
}

# _golem_recent_activity <n> <root> — 0 when golem N has visibly progressed within
# the last $idle_activity_window seconds (#1203). Every "idle at prompt" emission
# asks this first: the footer and transcript reads decide what the pane LOOKS
# like, and each footer redesign reopened a false idle (#517/#890/#1089/#1097,
# then a bare `· 1 shell` in #1203). A golem whose transcript was written moments
# ago is not idle whatever its footer says, so this covers the whole class at a
# turn boundary rather than one more regex arm.
#
# Signals, chosen so no gate-watch observer refreshes them:
#   - its Claude Code transcript (newest `*.jsonl` under the worktree's project
#     dir, named by transcript-dir.sh), written every record;
#   - its worktree's git index, touched by every add/commit/checkout. A linked
#     worktree's `.git` is a FILE (`gitdir: <path>`), so the index lives under
#     that path, not `<wt>/.git/index` — read the pointer.
# The index is NOT golem-exclusive: a read-only `git status` in that worktree
# (an operator, an IDE) rewrites it too (measured). No observer script runs git
# there, so the residual cost is a human-inspected golem staying muted for one
# window. NOT the status-cache JSON: observers rewrite it on every tick, so it
# would mute the alarm permanently.
#
# A FUTURE mtime (clock skew between a container and the host, a bad touch) is
# not "recent": a negative age would satisfy `-le $win` forever, so it is
# rejected and the idle verdict stands.
#
# The window cannot cover a long SILENT background job (a 7-minute pre-push writes
# nothing) — that is the registry's job (pane_registry_has_work). No evidence, a
# disabled window (0), or a malformed knob returns 1: the idle verdict stands and
# the alarm still fires (fail OPEN — never a silent mute).
_golem_recent_activity() {
    local n="$1" root="$2" win="$idle_activity_window"
    case "$win" in '' | *[!0-9]* | 0) return 1 ;; esac
    [ -n "$root" ] || return 1
    # No `-d "$wt"` precondition: the transcript is keyed by the worktree PATH, so
    # it is readable even when the worktree dir is not (container-visible-only).
    local wt="$root/$GOLEM_WORKTREE_DIR/issue-$n"
    local index="$wt/.git/index" line=""
    if [ -f "$wt/.git" ]; then
        IFS= read -r line <"$wt/.git" 2>/dev/null || true
        case "$line" in
            "gitdir: /"*) index="${line#gitdir: }/index" ;;
            "gitdir: "*) index="$wt/${line#gitdir: }/index" ;;
        esac
    fi
    local transcripts p m best=""
    # Without a folder name only the index answers.
    transcripts="$(transcript_dir "$wt" 2>/dev/null)" || transcripts="$wt/no-transcripts"
    for p in "$transcripts"/*.jsonl "$index"; do
        m="$(_mtime_epoch "$p")"
        [ -z "$m" ] && continue
        if [ -z "$best" ] || [ "$m" -gt "$best" ]; then
            best="$m"
        fi
    done
    [ -n "$best" ] || return 1
    local now age
    now="$("$DATE" +%s)" || return 1
    age=$((now - best))
    [ "$age" -ge 0 ] && [ "$age" -le "$win" ]
}

# Human-friendly "Nm" / "Ns" for a non-negative second count.
_fmt_age() {
    local s="$1"
    if [ "$s" -ge 60 ]; then
        command echo "$((s / 60))m"
    else
        command echo "${s}s"
    fi
}

# Print one liveness line per known golem: "<golem>\t<message>". A golem is
# "known" if it has a live golem-* tmux session OR a status-cache file (so the
# sweep covers headless/container golems with no TTY). A golem currently at a
# fresh feed gate is reported as gated rather than stalled. Golems with no
# detectable activity proxy at all are skipped (nothing to assert about them).
# With no repo root it can judge nothing, and says so in one row (#1671).
liveness_snapshot() {
    local status_dir="$1" feed="$2"
    local root sessions=""
    if ! root="$(repo_root 2>/dev/null)"; then
        _blind_row
        return 0
    fi

    # Set of golem numbers to consider: union of live sessions + cache files.
    # Space-delimited string set (dedup on insert) — bash 3.2 has no associative
    # arrays; keys are bare integers so a space-delimited set is exact and cheap.
    local golems=" " sess n f
    if command -v tmux >/dev/null 2>&1; then
        sessions="$(owner_sessions)" || _blind_row
        while IFS= read -r sess; do
            [ -z "$sess" ] && continue
            n="${sess#golem-}"
            _set_has "$golems" "$n" || golems="${golems}${n} "
        done <<<"$sessions"
    fi
    if [ -n "$status_dir" ] && [ -d "$status_dir" ]; then
        for f in "$status_dir"/golem-*.json "$status_dir"/issue-*.json; do
            [ -e "$f" ] || continue
            n="${f##*/}"
            n="${n#golem-}"
            n="${n#issue-}"
            n="${n%.json}"
            case "$n" in
                '' | *[!0-9]*) continue ;;
            esac
            _set_has "$golems" "$n" && continue
            # #1360: a cache-only golem (headless, or its session gone) is
            # scoped like a live one — another orchestrator's stays out.
            owner_visible "golem-$n" "$OWNER_ALL" || continue
            golems="${golems}${n} "
        done
    fi
    # Empty set is exactly the sentinel single space.
    [ "$golems" = " " ] && return 0

    # Golems currently at a fresh feed gate — reported as gated, not stalled.
    local gated=" "
    if [ -n "$feed" ] && [ -f "$feed" ]; then
        local g rest
        while IFS=$'\t' read -r g rest; do
            [ -z "$g" ] && continue
            # Bare id (#1527): a gate stamped with a key other than this
            # checkout's (a submodule's hook-derived key, or no local key at
            # all) is printed qualified, but still names a golem enumerated
            # here — report it gated, never stalled, as before the qualifier.
            n="$(_bare_golem "$g")"
            n="${n#golem-}"
            _set_has "$gated" "$n" || gated="${gated}${n} "
        done < <(feed_snapshot "$feed")
    fi

    local now act age pane pclass tclass _bg_n n_sess
    now="$("$DATE" +%s)"
    # Stable numeric order so successive snapshots line up for the operator.
    for n in $(command echo "$golems" | "$TR" ' ' '\n' | "$SORT" -n); do
        [ -z "$n" ] && continue
        if _set_has "$gated" "$n"; then
            command printf '%s\t%s\n' "golem-$n" "gated — awaiting decision (not a stall)"
            continue
        fi
        # Prefer a live pane read over the mtime heartbeat: it can tell "actually
        # working" (run-spinner) from "idle/errored at the prompt" (#229), which
        # the mtime proxy cannot. Best-effort — a headless/container golem with
        # no host-visible tmux session yields no class and falls through to the
        # transcript tier below.
        n_sess="$(golem_session_for "$n" 2>/dev/null)" || n_sess=""
        if [ -n "$n_sess" ] && command -v tmux >/dev/null 2>&1 && tmux has-session -t "=$n_sess" 2>/dev/null; then
            pane="$(tmux capture-pane -p -t "=$n_sess:" 2>/dev/null || true)"
            if [ -n "$pane" ]; then
                pclass="$(pane_liveness_class "$pane")"
                # #1097: open registered work is not idle — fall through to the
                # transcript tier, which renders it as `background`.
                if [ "$pclass" = idle ] && pane_registry_has_work "$n"; then
                    pclass=""
                fi
                case "$pclass" in
                    working)
                        command printf '%s\t%s\n' "golem-$n" "alive, working (esc-to-interrupt active)"
                        continue
                        ;;
                    died)
                        command printf '%s\t%s: %s (check pane)\n' \
                            "golem-$n" "$DIED_MSG_PREFIX" "$(pane_api_error_class "$pane")"
                        continue
                        ;;
                    idle)
                        if _golem_recent_activity "$n" "$root"; then
                            command printf '%s\t%s\n' "golem-$n" "$RECENT_ACTIVITY_MSG"
                            continue
                        fi
                        # #977 suggestion annotation, as in panes_snapshot().
                        command printf '%s\t%s%s\n' "golem-$n" \
                            "⚠ idle at prompt — process up, not advancing (check pane)" \
                            "$(pane_suggestion_suffix "$n_sess")"
                        continue
                        ;;
                esac
            fi
        fi
        # Transcript tier (#248): the pane read did not classify this golem — it
        # has no host-visible tmux session (headless / CI / container-visible-only)
        # or the pane was indeterminate. Read the same working/idle/errored signal
        # from the golem's on-disk Claude Code transcript, which needs no TTY, so a
        # headless golem that errored on line 1 and went idle (#229) is caught here
        # instead of falling through to the mtime heartbeat that cannot see it.
        # Best-effort like the pane read: any non-zero exit (no host transcript —
        # e.g. a Mode-3 container golem — / no jq / indeterminate) falls through to
        # the mtime heartbeat below. golem-transcript-liveness.sh resolves the same
        # <projects>/<slug>/ transcript golem-token-scrape.sh does.
        # _LIBRARIAN_CONFIG_LOADED: config.sh read librarian.toml when the watch
        # started and exported it, so a poll must not read it again per golem.
        if [ -x "$SCRIPT_DIR/golem-transcript-liveness.sh" ]; then
            tclass="$(_LIBRARIAN_CONFIG_LOADED=1 "$SCRIPT_DIR/golem-transcript-liveness.sh" \
                "$root/$GOLEM_WORKTREE_DIR/issue-$n" 2>/dev/null || true)"
            case "$tclass" in
                working)
                    command printf '%s\t%s\n' "golem-$n" "alive, working (transcript: turn in flight)"
                    continue
                    ;;
                background)
                    # #949: the turn ended but registered background work is still
                    # open (a run_in_background Bash task, a Monitor, or a Workflow
                    # harness). Reported as WORKING, not idle — a false "idle at
                    # prompt" on exactly this state is the bug #890 measured five
                    # times in one session.
                    #
                    # The item count is a nicety, so it is read fail-soft: any
                    # non-numeric answer still renders as working, because the
                    # CLASS already established that. Deriving the verdict from
                    # this second call instead would make a stripped-PATH failure
                    # here silently undo the classifier's finding.
                    #
                    # --worktree, not --status-dir: it lets golem-work.sh derive
                    # the id and the status dir from the SUBJECT together, honoring
                    # a custom GOLEM_STATUS_DIR at any GOLEM_WORKTREE_DIR depth —
                    # the same reason the classifier passes it (#949).
                    _bg_n="$(_LIBRARIAN_CONFIG_LOADED=1 "$SCRIPT_DIR/golem-work.sh" count \
                        --worktree "$root/$GOLEM_WORKTREE_DIR/issue-$n" 2>/dev/null || command echo "")"
                    case "$_bg_n" in
                        '' | *[!0-9]* | 0)
                            command printf '%s\t%s\n' "golem-$n" "alive, working (background work open)"
                            ;;
                        1)
                            command printf '%s\t%s\n' "golem-$n" "alive, working (background: 1 item)"
                            ;;
                        *)
                            command printf '%s\t%s\n' "golem-$n" "alive, working (background: $_bg_n items)"
                            ;;
                    esac
                    continue
                    ;;
                idle)
                    if _golem_recent_activity "$n" "$root"; then
                        command printf '%s\t%s\n' "golem-$n" "$RECENT_ACTIVITY_MSG"
                    else
                        command printf '%s\t%s\n' "golem-$n" "⚠ idle at prompt — process up, not advancing (transcript: turn ended)"
                    fi
                    continue
                    ;;
                errored)
                    if _golem_recent_activity "$n" "$root"; then
                        command printf '%s\t%s\n' "golem-$n" "$RECENT_ACTIVITY_MSG"
                    else
                        command printf '%s\t%s\n' "golem-$n" "⚠ idle at prompt — errored and idle (transcript: command error, check pane)"
                    fi
                    continue
                    ;;
            esac
        fi
        act="$(_golem_last_activity "$n" "$root" "$status_dir")"
        [ -z "$act" ] && continue
        age=$((now - act))
        [ "$age" -lt 0 ] && age=0
        if [ "$age" -gt "$stall_threshold" ]; then
            command printf '%s\t%s\n' "golem-$n" "possible stall — no progress for $(_fmt_age "$age")"
        else
            command printf '%s\t%s\n' "golem-$n" "alive (process up, last activity $(_fmt_age "$age") ago)"
        fi
    done
}

# ---------------------------------------------------------------------------
# Liveness stream dedup (issue #489)
# ---------------------------------------------------------------------------
# The liveness stream used to re-emit every golem's line every
# GOLEM_HEARTBEAT_INTERVAL unconditionally — ~one line per golem per minute even
# when nothing changed, drowning the actionable transitions (working→idle,
# alive→stall, →gated). The gate channels (--stream/--stream-panes) never had this
# problem: they route through emit_transitions, which suppresses a standing line
# and emits only on a real per-golem change. #489 gives liveness the same dedup.
#
# emit_transitions keys on the EXACT per-golem message, so a message carrying a
# per-tick-volatile substring would defeat it — every tick would read as a new
# transition. Only two liveness lines are volatile: the mtime-heartbeat strings
# carry a `_fmt_age` value (`Nm`/`Ns`) that ticks every poll. liveness_stabilize
# canonicalizes those two to a stable CLASS (dropping the age) so a steady-state
# golem produces a byte-identical message tick-to-tick and emit_transitions
# suppresses it; a genuine class change (alive↔stall, →working, →idle, →gated)
# still changes the message and emits. Every other liveness line (working / idle /
# died / gated) is already age-free and passes through verbatim.
#
# The FULL-detail age is preserved on the PULL surface: --once-liveness and
# golem-status.sh's snapshot call liveness_snapshot directly, not this. Only the
# --stream-liveness push arm stabilizes, and only to gate the dedup.
liveness_stabilize() {
    local snapshot="$1" golem msg
    while IFS=$'\t' read -r golem msg; do
        [ -z "$golem" ] && continue
        case "$msg" in
            "alive (process up, last activity "*)
                msg="alive (process up)"
                ;;
            "possible stall — no progress for "*)
                msg="possible stall"
                ;;
        esac
        # #977: the suggestion annotation is VOLATILE — a suggestion appears and
        # vanishes on its own while the golem sits equally idle throughout. Left
        # in the key, its arrival/departure would read as a class CHANGE and
        # re-fire the per-golem line, which is the noise this whole function
        # exists to suppress (same reason the mtime age is stripped above).
        # Stripped as a SUFFIX, so an annotation is removed only where the
        # callers actually append it.
        case "$msg" in
            *"$SUGGESTION_ANNOT")
                msg="${msg%"$SUGGESTION_ANNOT"}"
                ;;
        esac
        command printf '%s\t%s\n' "$golem" "$msg"
    done <<<"$snapshot"
}

# summary_due <elapsed_seconds> <interval_seconds> — cadence gate for the slow
# aggregate liveness summary. Returns 0 (due) when elapsed >= interval; 1 (not
# due) when below, OR when interval is 0 (summary disabled) or non-numeric (a
# garbage GOLEM_LIVENESS_SUMMARY_INTERVAL must never crash the watch). Isolated
# as a pure function so the numeric guard is unit-testable without the infinite
# --stream-liveness loop. bash-3.2 clean (no arithmetic on unvalidated input).
summary_due() {
    local elapsed="$1" interval="$2"
    case "$elapsed" in '' | *[!0-9]*) return 1 ;; esac
    case "$interval" in '' | *[!0-9]* | 0) return 1 ;; esac
    [ "$elapsed" -ge "$interval" ] && return 0
    return 1
}

# summary_enabled <interval_seconds> — true when the aggregate summary is enabled
# at all (a positive numeric interval). A 0 or non-numeric interval disables the
# summary ENTIRELY, so the drive arm gates even the ONE-TIME startup summary on
# this (not just the periodic re-emission on summary_due) — otherwise interval=0
# would still print one startup line, contradicting the documented "0 disables it"
# (#489 review). Shares summary_due's numeric-guard shape; bash-3.2 clean.
summary_enabled() {
    case "$1" in '' | *[!0-9]* | 0) return 1 ;; esac
    return 0
}

# liveness_summary <snapshot> — collapse a liveness snapshot to ONE aggregate
# fleet line so the transition-deduped stream still carries a periodic positive
# "the watch is alive" heartbeat without the per-golem flood (issue #489). Counts
# each golem's class from its message; `alive, working` (pane/transcript spinner)
# and the mtime `process up` heartbeat both count as "alive". Emits nothing on an
# empty snapshot (no golems ⇒ nothing to summarize). One line per fleet, so at the
# default 15-min cadence this is ~60× less volume than the old per-golem minute
# heartbeat. Output: "liveness-summary\tA alive, I idle, S stalled, G gated, D died (N golems)".
liveness_summary() {
    local snapshot="$1" golem msg
    local alive=0 idle=0 stalled=0 gated=0 died=0 total=0
    while IFS=$'\t' read -r golem msg; do
        [ -z "$golem" ] && continue
        [ "$golem" = "$WATCH_ID" ] && continue
        total=$((total + 1))
        case "$msg" in
            *"died — API error"*) died=$((died + 1)) ;;
            *"idle at prompt"*) idle=$((idle + 1)) ;;
            *"possible stall"*) stalled=$((stalled + 1)) ;;
            *"gated"*) gated=$((gated + 1)) ;;
            *"alive"*) alive=$((alive + 1)) ;;
        esac
    done <<<"$snapshot"
    [ "$total" -eq 0 ] && return 0
    command printf '%s\t%d alive, %d idle, %d stalled, %d gated, %d died (%d golems)\n' \
        "liveness-summary" "$alive" "$idle" "$stalled" "$gated" "$died" "$total"
}

# ---------------------------------------------------------------------------
# Drive
# ---------------------------------------------------------------------------
# Main-guard: only when EXECUTED (not sourced) do we parse the mode argument and
# enter the drive block. Sourcing the script (unit tests) defines the functions
# above and stops here, so calling _fmt_age / pane_is_* / emit_transitions in a
# test never triggers the snapshot loops or the `exit` calls below.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then

    # --all (#1360) is accepted in any position and stripped before the
    # positional parse below, so `<mode> [--emit-existing]` keeps its shape. The
    # rotate-through-`set --` form avoids an array, whose empty expansion trips
    # `set -u` on bash 3.2.
    _argc=$#
    while [ "$_argc" -gt 0 ]; do
        _a="$1"
        shift
        _argc=$((_argc - 1))
        if [ "$_a" = --all ]; then
            OWNER_ALL=1
        else
            set -- "$@" "$_a"
        fi
    done

    mode="--once"
    case "${1:-}" in
        --once | --stream | --once-panes | --stream-panes | --once-liveness | --stream-liveness) mode="$1" ;;
        "") mode="--once" ;;
        *)
            command echo "golem-gate-watch: unknown mode '$1' (want --once|--stream|--once-panes|--stream-panes|--once-liveness|--stream-liveness)" >&2
            exit 2
            ;;
    esac

    # Optional second arg (#1090): `--emit-existing` drops the silent startup
    # prime on the two GATE streams, so a gate already open at (re)arm is pushed
    # once instead of hidden until it clears. Anything else — including the flag
    # on a mode it does not apply to — exits 2: an ignored typo would quietly
    # restore the very prime the caller asked to drop.
    prime=1
    case "${2:-}" in
        "") ;;
        --emit-existing)
            case "$mode" in
                --stream | --stream-panes) prime=0 ;;
                *)
                    command echo "golem-gate-watch: --emit-existing applies only to --stream|--stream-panes, not '$mode'" >&2
                    exit 2
                    ;;
            esac
            ;;
        *)
            command echo "golem-gate-watch: unknown option '$2' (want --emit-existing after --stream|--stream-panes)" >&2
            exit 2
            ;;
    esac
    if [ "$#" -gt 2 ]; then
        command echo "golem-gate-watch: unexpected argument '$3'" >&2
        exit 2
    fi

    case "$mode" in --stream*) golem_enter_root ;; esac
    status_dir="$(resolve_status_dir || true)"
    feed="${status_dir:+$status_dir/feed.jsonl}"
    # On a git too old to name the root, every mode would otherwise print nothing,
    # which reads as "no gates open" (#1551). Said once here, not per sweep.
    [ -n "$status_dir" ] || git_answers_path_format 2>/dev/null ||
        command echo "golem-gate-watch: git is older than 2.31, so the repo root cannot be resolved: gates and liveness are NOT being reported" >&2
    # The owner lookup's cache fallback reads the same status dir; resolve it
    # once here instead of once per golem per poll.
    OWNER_STATUS_DIR="${OWNER_STATUS_DIR:-$status_dir}"

    case "$mode" in
        --once)
            stream_feed_snapshot "$feed"
            exit 0
            ;;
        --once-panes)
            panes_snapshot | owner_scope
            exit 0
            ;;
        --stream)
            # Prime from the current state so pre-existing gates are not replayed as
            # new (unless --emit-existing, #1090, which emits them once), then emit
            # only genuine transitions thereafter. feed_snapshot_live
            # applies the #446 ghost filter so a torn-down golem never streams as a
            # fresh transition.
            emit_transitions "$(stream_feed_snapshot "$feed")" "$prime"
            while :; do
                "$SLEEP" "$interval"
                emit_transitions "$(stream_feed_snapshot "$feed")" 0
            done
            ;;
        --stream-panes)
            # panes_snapshot -> confirm_turn_end -> emit_transitions. confirm_turn_end
            # applies the two-consecutive-poll debounce to the turn-end/idle line only
            # (#447): a golem must look idle on two successive polls before its line is
            # passed on, so a momentary between-turns render never pushes a false idle;
            # real gates (plan/permission/fork) pass straight through. emit_transitions
            # then dedups the confirmed standing line to a single push. Note this means
            # a genuine idle takes prime + 1 poll (two observations) to surface — the
            # confirmation the issue asks for.
            # --emit-existing (#1090) emits the confirmed startup snapshot, which the
            # debounce has already stripped of any unconfirmed idle line — so only
            # real gates surface at arm time; an idle still waits one more poll.
            # confirm_turn_end and emit_transitions BOTH mutate module state, so
            # each must run in THIS shell — only the inner panes_snapshot capture is
            # a subshell. confirm_turn_end writes CONFIRMED_SNAPSHOT; emit_transitions
            # reads it.
            confirm_turn_end "$(panes_snapshot)"
            emit_transitions "$(owner_scope <<<"$CONFIRMED_SNAPSHOT")" "$prime"
            while :; do
                "$SLEEP" "$interval"
                confirm_turn_end "$(panes_snapshot)"
                emit_transitions "$(owner_scope <<<"$CONFIRMED_SNAPSHOT")" 0
            done
            ;;
        --once-liveness)
            liveness_snapshot "$status_dir" "$feed" | owner_scope
            exit 0
            ;;
        --stream-liveness)
            # Transition-deduped (issue #489). The heartbeat used to re-emit every
            # golem's line every GOLEM_HEARTBEAT_INTERVAL unconditionally, flooding
            # live context with "still alive" lines that said nothing changed. Now it
            # routes each snapshot through liveness_stabilize (drops the volatile
            # mtime age so a steady class is byte-identical tick-to-tick) then
            # emit_transitions — the SAME per-golem dedup the gate channels use — so
            # only a real class change (working→idle, alive→stall, →gated, →died)
            # emits a line. A slow aggregate liveness_summary line still confirms the
            # watch is alive without the per-golem flood: emitted once at startup and
            # then every GOLEM_LIVENESS_SUMMARY_INTERVAL. A 0 (or non-numeric)
            # interval disables the summary ENTIRELY — including the startup line —
            # via summary_enabled(), so "0 disables it" holds literally (#489 review).
            # emit_transitions mutates the module-global LAST_EMIT, so — like the
            # --stream / --stream-panes arms — it MUST run in THIS shell, not a
            # subshell; only the inner liveness_snapshot capture is a subshell.
            snap="$(liveness_snapshot "$status_dir" "$feed")"
            emit_transitions "$(liveness_stabilize "$snap" | owner_scope)" 1
            summary_enabled "$summary_interval" && liveness_summary "$snap"
            since_summary=0
            while :; do
                "$SLEEP" "$heartbeat_interval"
                snap="$(liveness_snapshot "$status_dir" "$feed")"
                emit_transitions "$(liveness_stabilize "$snap" | owner_scope)" 0
                since_summary=$((since_summary + heartbeat_interval))
                if summary_due "$since_summary" "$summary_interval"; then
                    liveness_summary "$snap"
                    since_summary=0
                fi
            done
            ;;
    esac

fi
