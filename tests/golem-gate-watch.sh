#!/usr/bin/env bash
# Behavioral regression test for plugins/workflow/scripts/golem-gate-watch.sh.
#
# Guards issue #24: the feed_snapshot() jq filter called `.ts | fromdateiso8601`
# on every entry. A legacy feed line written before the timestamp convention has
# no `.ts` field, so jq threw `strptime/1 requires string inputs and arguments`
# and exited non-zero. The script's `2>/dev/null` swallowed the error and the
# `--once` snapshot returned EMPTY — silently dropping ALL feed-blocked golems
# from the BLOCKED display, including golems carrying valid `gate` events. The
# fix guards the timestamp (`if (.ts|type)=="string" and .ts!="" then ... else
# true end`) so a missing or empty `.ts` line is treated as fresh rather than
# aborting the whole pipeline, while a present-and-stale `.ts` still ages out.
#
# This is the first BEHAVIORAL gate in the suite (the others are structural):
# it builds a throwaway git repo, plants a feed.jsonl, runs the REAL script
# `--once`, and asserts the snapshot. Two cases cover both branches of the fix:
#   1. legacy no-`ts` + valid dated gate -> both survive (the regression)
#   2. a present-but-stale `.ts` outside the TTL window -> excluded (the
#      symmetrical half, so a future refactor dropping the TTL check is caught)
#
# THIS FILE IS A THIN ENTRY POINT (issue #564). The cases live in per-area
# fragments under tests/gate-watch/, and the shared drivers
# (_run_once_snapshot / _run_liveness_snapshot* / the pane helpers) live in
# tests/lib/gate-watch-sandbox.sh. The explicit FRAGMENTS list below fixes the
# source order and is guarded, so an unwired fragment cannot silently contribute
# zero tests.
#
# Pure bash + coreutils + git + jq; skips cleanly when jq is absent
# (feed_snapshot itself no-ops without jq). GOLEM_WORKTREE_DIR/GOLEM_STATUS_DIR
# are pinned at the invocation site so an exported value from a live golem
# session or a project `.envrc` cannot redirect the script to a real feed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

# The script under test. Read by tests/lib/gate-watch-sandbox.sh and the area
# fragments, both sourced below — shellcheck analyses one file at a time and so
# cannot see those uses.
# shellcheck disable=SC2034  # consumed by the sourced drivers/fragments, not by this file
GATE_WATCH="$REPO_ROOT/plugins/workflow/scripts/golem-gate-watch.sh"

test_suite "golem-gate-watch feed snapshot + liveness + helpers (#24, #28, #38, #82, #229, #248, #446, #447, #489)"
# --- Shared drivers + area fragments ----------------------------------------

# shellcheck source=tests/lib/fragments.sh
source "$SCRIPT_DIR/lib/fragments.sh"
# shellcheck source=tests/lib/gate-watch-sandbox.sh
source "$SCRIPT_DIR/lib/gate-watch-sandbox.sh"
# shellcheck source=tests/lib/old-git-stub.sh
source "$SCRIPT_DIR/lib/old-git-stub.sh"

source_fragments "$SCRIPT_DIR/gate-watch" \
    10-feed-snapshot.sh \
    20-liveness.sh \
    30-helpers-and-modes.sh \
    35-current-rendering.sh \
    40-stream-dedup.sh \
    50-prompt-line.sh \
    60-pane-registry.sh \
    70-classifiers-load.sh \
    80-idle-activity.sh \
    90-owner-filter.sh

# --- Run all tests ----------------------------------------------------------

run_fragment_test test_legacy_line_does_not_drop_golems "Legacy no-ts feed line does not drop all BLOCKED golems"
run_fragment_test test_absolute_status_dir_resolves "An absolute GOLEM_STATUS_DIR resolves to itself, never joined onto the root (#1188)"
run_fragment_test test_stale_ts_gate_ages_out "Stale dated gate ages out while no-ts golem stays fresh"
run_fragment_test test_empty_ts_treated_as_fresh "Empty-string ts is treated as fresh, not a crash"
run_fragment_test test_escalation_surfaces_labelled "Escalation surfaces in BLOCKED, labelled distinctly; idle excluded"
run_fragment_test test_resolved_supersedes_gate "Resolved line supersedes a stale gate; still-gated golem surfaces (#422)"
run_fragment_test test_cross_repo_same_id_two_entries "Two repos' golem-16 gates are two BLOCKED entries (#1527)"
run_fragment_test test_cross_repo_resolved_is_targeted "A resolved for repo A clears only A's gate (#1527)"
run_fragment_test test_repo_less_line_never_clears_stamped_gate "A repo-less line never clears a repo-stamped gate (#1539)"
run_fragment_test test_repo_less_gate_raises_but_never_masks "A repo-less gate raises over idle but never ages out or masks a stamped gate (#1539)"
run_fragment_test test_all_repo_less_feed_is_latest_wins "An all-repo-less feed stays latest-wins per golem (#1539)"
run_fragment_test test_local_repo_prints_bare_id "This checkout's repo prints bare; another repo is qualified (#1527)"
run_fragment_test test_hostile_repo_cannot_split_tsv "A hostile repo value cannot split the snapshot TSV (#1527)"
run_fragment_test test_liveness_gated_by_qualified_id "Liveness: a gate under a non-local repo key still reads gated (#1527)"
run_fragment_test test_golem_question_sentinel_excluded "Orphan golem-? sentinel is filtered while a real gate still surfaces (#323)"
run_fragment_test test_jq_absent_is_silent_noop "jq absent from PATH: --once is a silent no-op despite a fresh gate"
run_fragment_test test_liveness_fresh_is_alive "Liveness: fresh-activity golem reports alive (process up), not 'advancing'"
run_fragment_test test_liveness_stale_is_possible_stall "Liveness: old-activity golem flagged a possible stall (exit 0)"
run_fragment_test test_liveness_gated_not_stalled "Liveness: gated golem reported gated, not stalled"
run_fragment_test test_liveness_threshold_env_overridable "Liveness: GOLEM_STALL_THRESHOLD is env-overridable"
run_fragment_test test_liveness_pane_working_wiring "Liveness wiring: working pane -> 'alive, working' (pane wins over mtime)"
run_fragment_test test_liveness_pane_idle_wiring "Liveness wiring: idle pane (#229) -> 'idle at prompt' (pane wins over mtime)"
run_fragment_test test_liveness_pane_died_wiring "Liveness wiring: died pane (#446) -> DIED label with class (pane wins over mtime)"
run_fragment_test test_liveness_pane_indeterminate_falls_through "Liveness wiring: indeterminate pane falls through to mtime heartbeat"
run_fragment_test test_liveness_pane_own_work_wiring "Liveness wiring: own-work-pending pane falls through to mtime heartbeat, not idle (#517)"
run_fragment_test test_liveness_pane_blank_capture_falls_through "Liveness wiring: blank capture-pane (guard false) falls through to mtime heartbeat"
run_fragment_test test_liveness_transcript_working_wiring "Liveness transcript (#248): turn-in-flight -> 'alive, working' (transcript wins over mtime)"
run_fragment_test test_liveness_transcript_idle_wiring "Liveness transcript (#248): turn-ended -> 'idle at prompt' (headless #229 analog)"
run_fragment_test test_liveness_transcript_errored_wiring "Liveness transcript (#248): isApiErrorMessage -> 'errored and idle'"
run_fragment_test test_liveness_transcript_sidechain_not_masking "Liveness transcript (#248): sidechain churn does not mask a top-level idle"
run_fragment_test test_liveness_transcript_missing_falls_through "Liveness transcript (#248): missing transcript falls through to mtime heartbeat"
run_fragment_test test_liveness_transcript_indeterminate_falls_through "Liveness transcript (#248): indeterminate transcript falls through to mtime heartbeat"
run_fragment_test test_liveness_transcript_background_wiring "Liveness registry (#949): open background work renders as WORKING, never 'idle at prompt'"
run_fragment_test test_liveness_transcript_unregistered_background_falls_through "Liveness registry (#949): an unregistered background turn falls through to the mtime heartbeat"
run_fragment_test test_liveness_transcript_background_renders_item_count "Liveness registry (#949): the rendered line carries the open-item count"
run_fragment_test test_liveness_transcript_background_singular_item "Liveness registry (#949): one open item renders in the singular"
run_fragment_test test_unknown_mode_exits_2 "Unknown mode exits 2 with a usage message"
run_fragment_test test_no_arg_defaults_to_once "No argument defaults to --once (not the error path)"
run_fragment_test test_fmt_age_formats "_fmt_age: seconds vs whole-minute formatting"
run_fragment_test test_pane_is_plan_gate "pane_is_plan_gate matches plan overlays, not work output"
run_fragment_test test_pane_is_gate "pane_is_gate matches the generic permission overlay only"
run_fragment_test test_pane_is_fork "pane_is_fork matches the AskUserQuestion escalation fork overlay"
run_fragment_test test_pane_is_fork_footer_anchored "pane_is_fork is footer-anchored (no self-trip on scrolled text)"
run_fragment_test test_pane_fork_plan_precedence "pane_is_plan_gate wins over pane_is_fork on a plan+fork pane"
run_fragment_test test_panes_snapshot_dispatch "panes_snapshot dispatch order + labels (plan/gate/fork) end-to-end"
run_fragment_test test_pane_is_multi_question_form "pane_is_multi_question_form needs BOTH the fork footer and a widget glyph (#467)"
run_fragment_test test_pane_multi_question_form_above_footer "pane_is_multi_question_form detects a tab bar scrolled above the footer (#467)"
run_fragment_test test_pane_multi_question_form_no_self_trip "pane_is_multi_question_form does not self-trip on a working golem's pane (#467)"
run_fragment_test test_pane_multi_question_form_error_window "pane_is_multi_question_form: exact \$pane_error_lines boundary + GOLEM_PANE_ERROR_LINES override (#467)"
run_fragment_test test_pane_multi_question_form_prose_scrollback "pane_is_multi_question_form: glyph-bearing prose in scrollback does not fake a form (#467)"
run_fragment_test test_pane_multi_question_form_single_question_not_multi "pane_is_multi_question_form: a SINGLE-question form is not multi; gate still surfaced as a fork (#986)"
run_fragment_test test_pane_multi_question_form_false_negative_two_question_bar "pane_is_multi_question_form: FALSE-NEGATIVE direction — a two-question bar stays labelled (regression guard; passes pre-#986) (#986)"
run_fragment_test test_pane_multi_question_form_scrolled_off_top "pane_is_multi_question_form: a tab bar scrolled off the VISIBLE pane is detected via its own scrollback read (#1010)"
run_fragment_test test_pane_multi_question_form_scrolled_off_top_prose "pane_is_multi_question_form: glyph-bearing prose in SCROLLBACK does not fake a form (#1010)"
run_fragment_test test_pane_multi_question_form_scrollback_window "pane_is_multi_question_form: scrollback depth + GOLEM_PANE_SCROLLBACK_LINES override (#1010)"
run_fragment_test test_panes_snapshot_multi_session_scrollback "panes_snapshot: with two live golems, only the session whose scrollback holds the bar is labelled a form (#1010)"
run_fragment_test test_pane_multi_question_form_stale_bar_in_scrollback "pane_is_multi_question_form: a stale tab bar in scrollback labels a later fork a form — pinned asymmetry (#1010)"
run_fragment_test test_pane_multi_question_form_scrollback_session "pane_is_multi_question_form: the scrollback read targets the session it was given (#1010)"
run_fragment_test test_pane_multi_question_form_scrollback_malformed_knob "pane_is_multi_question_form: a malformed GOLEM_PANE_SCROLLBACK_LINES falls back to the default (#1010)"
run_fragment_test test_pane_multi_question_form_scrollback_fallback "pane_is_multi_question_form: no session / no tmux / empty capture fall back to the visible pane (#1010)"
run_fragment_test test_panes_snapshot_multi_question_dispatch "panes_snapshot: form label wins over the fork label; fork stays plain (#467)"
run_fragment_test test_current_rendering_captures "every 2.1.358 capture classifies as its real screen (#1792)"
run_fragment_test test_current_rendering_dispatch "panes_snapshot labels the 2.1.358 question, review and WebFetch screens (#1792)"
run_fragment_test test_current_rendering_quoted_text "2.1.358 modal text quoted in work output is not a gate (#1792)"
run_fragment_test test_current_rendering_nearest_header "narrow pane: the nearest Ask header decides form vs single (#1792)"
run_fragment_test test_current_rendering_modal_text "model-written modal text cannot change the gate class (#1792)"
run_fragment_test test_current_rendering_wrapped_footer "a wrapped 2.1.358 footer is joined, never across a blank line (#1792)"
run_fragment_test test_current_rendering_liveness "pane_liveness_class reads the 2.1.358 idle, own-work and error screens (#1792)"
run_fragment_test test_current_rendering_prompt_line "pane_prompt_line_class reads the 2.1.358 input line (#1792)"
run_fragment_test test_current_rendering_mode "pane_mode_class reads the 2.1.358 mode footers (#1792)"
run_fragment_test test_pane_is_turn_end "pane_is_turn_end matches the turn-ended/idle-at-prompt footer only (#447)"
run_fragment_test test_pane_is_turn_end_footer_anchored "pane_is_turn_end is footer-anchored (no self-trip on scrolled text)"
run_fragment_test test_pane_is_turn_end_pending_own_work "pane_is_turn_end excludes a golem parked on its OWN monitors/workflow; real idle preserved (#517)"
run_fragment_test test_pane_pending_own_work "pane_pending_own_work matches own-work chrome only, not bare-word prose (#517)"
run_fragment_test test_panes_snapshot_turn_end_dispatch "panes_snapshot emits idle-at-prompt as last-resort; overlay wins (#447)"
run_fragment_test test_pane_footer_lines_env_overridable "pane matchers: GOLEM_PANE_FOOTER_LINES is env-overridable both directions (#458)"
run_fragment_test test_confirm_turn_end_debounce "confirm_turn_end: two-consecutive-poll debounce on the idle line; gates immediate (#447)"
run_fragment_test test_pane_liveness_class "pane_liveness_class: spinner=working, error/idle footer=idle, spinner wins"
run_fragment_test test_emit_transitions_dedup "emit_transitions: prime/standing/new/changed/re-gate dedup"
run_fragment_test test_liveness_stabilize_strips_age "liveness_stabilize: mtime age stripped to a stable class; other lines verbatim (#489)"
run_fragment_test test_blind_row_is_never_swallowed_or_counted "The blind-watch row prints while priming, dedups, and is not a golem in the summary (#1671)"
run_fragment_test test_liveness_blind_row_when_only_the_listing_fails "liveness_snapshot: a failed session listing prints the blind row and keeps the cache golems (#1671)"
run_fragment_test test_liveness_stream_dedup "liveness stream: steady state silent, class change emits (#489 AC1/AC2/AC4)"
run_fragment_test test_liveness_summary_counts "liveness_summary: aggregate class counts; empty snapshot silent (#489)"
run_fragment_test test_summary_due "summary_due: cadence gate; 0/non-numeric interval disables (#489)"
run_fragment_test test_summary_enabled "summary_enabled: 0/empty/non-numeric disables the startup summary too (#489)"
run_fragment_test test_summary_interval_env_overridable "GOLEM_LIVENESS_SUMMARY_INTERVAL is env-overridable (#489)"
run_fragment_test test_heartbeat_interval_numeric_coercion "GOLEM_HEARTBEAT_INTERVAL non-numeric coerced to 60, no watch crash (#489)"
run_fragment_test test_ghost_gate_dropped_when_no_trace "Ghost filter: gated golem with no live trace dropped from BLOCKED (#446)"
run_fragment_test test_old_git_cli_says_gates_are_not_reported "CLI: a git without --path-format is reported once, never as an empty gate list (#1551)"
run_fragment_test test_pane_is_api_error "pane_is_api_error: matches API-error death, spinner vetoes, classifies retriable/terminal (#446)"
run_fragment_test test_panes_snapshot_died_dispatch "panes_snapshot: died-on-API-error emits DIED before turn-end; modal gates still win (#446)"
run_fragment_test test_stream_emit_existing_feed "--stream --emit-existing surfaces an open gate at startup; default primes quietly (#1090)"
run_fragment_test test_stream_emit_existing_feed_emits_once "--stream --emit-existing: startup gate emitted once, deduped on later polls (#1090)"
run_fragment_test test_stream_cross_repo_same_id_dedup "Stream: two repos' golem-16 each emitted once, never flip-flopped (#1527)"
run_fragment_test test_stream_panes_emit_existing_plan_gate "--stream-panes --emit-existing surfaces an open plan gate at startup; default quiet (#1090)"
run_fragment_test test_stream_panes_emit_existing_emits_once "--stream-panes --emit-existing: startup gate emitted once, deduped on later polls (#1090)"
run_fragment_test test_stream_panes_idle_debounce_survives_emit_existing "--stream-panes: idle debounced at startup with or without --emit-existing (#447/#1090)"
run_fragment_test test_stream_panes_emit_existing_died_at_rearm "--stream-panes --emit-existing surfaces a golem stopped on an API error at re-arm (#1090)"
run_fragment_test test_emit_existing_rejected_elsewhere "--emit-existing on another mode, or a typo'd option, exits 2 (#1090)"

run_fragment_test test_pane_prompt_line_class "pane_prompt_line_class: dim=suggestion, plain=input, bare=empty (#977)"
run_fragment_test test_pane_prompt_line_class_unknown_not_empty "pane_prompt_line_class: unreadable/glyph-less pane is unknown, NOT empty (#977)"
run_fragment_test test_pane_prompt_line_class_footer_anchored "pane_prompt_line_class is footer-anchored (no self-trip on scrolled text) (#977)"
run_fragment_test test_pane_prompt_line_class_last_line_wins "pane_prompt_line_class reads the LAST prompt line, not a submitted history one (#977)"
run_fragment_test test_pane_prompt_line_class_queued "pane_prompt_line_class: each queued marker classifies queued on its own (#1464)"
run_fragment_test test_panes_snapshot_suggestion_annotation "panes_snapshot annotates a suggestion; plain idle line byte-identical (#977)"
run_fragment_test test_liveness_stabilize_strips_suggestion_annotation "liveness_stabilize strips the volatile suggestion annotation (#977)"

run_fragment_test test_confirm_turn_end_suggestion_annotation "confirm_turn_end: annotated idle still debounced; annotation survives (#977 review)"
run_fragment_test test_liveness_pane_suggestion_annotation "liveness_snapshot idle arm annotates a suggestion end-to-end (#977 review)"

run_fragment_test test_strip_sgr_unterminated_csi "_strip_sgr: unterminated CSI does not invent an empty prompt (#977 review)"

run_fragment_test test_panes_stream_suggestion_flicker_dedup "panes stream: a suggestion flicker does not re-emit the standing idle line (#977 cycle-2)"
run_fragment_test test_panes_snapshot_input_not_annotated "panes_snapshot: real queued input is not annotated as a suggestion (#977 cycle-2)"

run_fragment_test test_pane_prompt_line_class_glyph_in_text "pane_prompt_line_class: a glyph INSIDE the buffer text does not hide the dim run (#977 cycle-3)"

run_fragment_test test_pane_registry_live_entry_suppresses_idle "pane registry (#1097): a live registered job suppresses idle on an unmatched footer"
run_fragment_test test_pane_registry_absent_reports_idle "pane registry (#1097): no registry, the unmatched footer is still idle (control)"
run_fragment_test test_pane_registry_expired_or_completed_reports_idle "pane registry (#1097): expired or completed entries do not suppress idle"
run_fragment_test test_pane_registry_unreadable_is_todays_output "pane registry (#1097): unreadable registry yields byte-identical output (fails open)"
run_fragment_test test_pane_registry_never_mutes_a_gate "pane registry (#1097): a live entry never mutes a real gate"
run_fragment_test test_pane_registry_stream_panes "pane registry (#1097): --stream-panes never pushes idle with live work; control does"
run_fragment_test test_pane_registry_liveness_consistent "pane registry (#1097): liveness pane-idle verdict yields to live registered work"
run_fragment_test test_pane_registry_mutation_removes_guard "pane registry (#1097): mutant without the guard reports idle (AC1 not vacuous)"
run_fragment_test test_pane_registry_bounded_read_fails_open "pane registry (#1097): a hung registry read is bounded and fails open"
run_fragment_test test_pane_registry_garbage_answer_fails_open "pane registry (#1097): a non-numeric or failing registry answer fails open"
run_fragment_test test_missing_classifiers_fails_loud "Missing classifiers fragment fails loud; handoff-relaunch refuses (#1109)"
run_fragment_test test_missing_prompt_line_fails_loud "Missing prompt-line fragment fails loud; handoff-relaunch refuses (#1502)"
run_fragment_test test_missing_transcript_dir_fails_loud "Missing transcript-dir.sh fails loud; handoff-relaunch refuses (#1786)"
run_fragment_test test_idle_activity_issue_footers_are_own_work "idle activity (#1203): every footer from the issue reads own work, not idle"
run_fragment_test test_idle_activity_shell_arm_is_anchored "idle activity (#1203): shell prose without the footer bullet stays idle"
run_fragment_test test_idle_activity_fresh_transcript_suppresses_push "idle activity (#1203): a fresh transcript suppresses the idle push"
run_fragment_test test_idle_activity_fresh_index_suppresses_push "idle activity (#1203): a fresh worktree index suppresses the idle push"
run_fragment_test test_idle_activity_relative_gitdir_index "idle activity (#1203): a relative gitdir pointer still finds the index"
run_fragment_test test_idle_activity_plain_gitdir_index "idle activity (#1203): a plain .git directory's index is read"
run_fragment_test test_idle_activity_future_mtime_is_not_recent "idle activity (#1203): a future-dated mtime never mutes the alert"
run_fragment_test test_idle_activity_stale_golem_still_alerts "idle activity (#1203): a stale golem still alerts (no regression)"
run_fragment_test test_idle_activity_window_off_or_malformed_alerts "idle activity (#1203): window 0 or malformed fails open to the alert"
run_fragment_test test_idle_activity_liveness_pane_arm "idle activity (#1203): liveness pane-idle arm honors the gate"
run_fragment_test test_idle_activity_liveness_transcript_arms "idle activity (#1203): liveness transcript idle/errored arms honor the gate"
run_fragment_test test_owner_feed_default_view "ownership (#1360): feed default view shows mine + marked unknown, hides another owner's"
run_fragment_test test_owner_feed_all_view "ownership (#1360): feed --all shows every golem tagged with its owner"
run_fragment_test test_owner_scope_qualified_id "Owner scope passes a golem-N@<repo> id verbatim, never hiding it (#1527)"
run_fragment_test test_owner_panes_default_and_all "ownership (#1360): panes default view vs --all"
run_fragment_test test_owner_liveness_default_and_all "ownership (#1360): liveness scopes live sessions AND the cache glob"
run_fragment_test test_owner_human_sees_all_unmarked "ownership (#1360): no identity sees the whole host, unmarked"
run_fragment_test test_owner_stream_panes_scoped "ownership (#1360): --stream-panes scopes its pushes; --all accepted mid-argv"
run_fragment_test test_owner_all_keeps_arg_errors "ownership (#1360): --all keeps unknown-argument exit 2"
run_fragment_test test_owner_override_does_not_hide_gate "ownership (#1360): an override feed line does not hide a pending gate"
run_fragment_test test_owner_panes_unresolvable_session_reported "#1357: an unresolvable golem session is reported, never skipped"
run_fragment_test test_foreign_qualified_gate_not_ghost_filtered "Ghost filter: another repo's golem-N@<repo> gate is not judged by local traces (#1538)"
run_fragment_test test_submodule_hook_key_keeps_ghost_filter "Ghost filter: a submodule's hook-derived local key keeps ghost filtering (#1538)"
run_fragment_test test_bare_repo_keys_exclude_the_parent "Ghost filter: a bare repo's local keys are its own, not its parent's (#1585)"
run_fragment_test test_no_local_key_surfaces_qualified_gate "Ghost filter: with no resolvable local key a qualified gate is surfaced (#1538)"
run_fragment_test test_only_root_key_surfaces_alias_gate "Ghost filter: with only the repo_root key resolved, an alias-keyed gate is surfaced (#1544)"
run_fragment_test test_old_git_yields_no_local_key "Ghost filter: a git without --path-format yields no local key, never a bogus one (#1551)"

generate_report
