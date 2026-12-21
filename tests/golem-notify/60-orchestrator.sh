# shellcheck shell=bash
# Owner field — golem-notify hook tests (#1360).
#
# golem-launch.sh stamps a golem's owning orchestrator into its env as
# GOLEM_ORCHESTRATOR; the hook copies it onto every feed line as `orchestrator`,
# so a reader can tell whose golem raised a gate. Unset, the field is OMITTED,
# keeping an unowned golem's line exactly the pre-#1360 keys (plus `repo`, #1467).
#
# Sourced by tests/validate-golem-notify.sh after tests/lib/golem-notify-sandbox.sh
# (new_sandbox, assert_valid_json). This fragment only DEFINES test functions.

# _run_notify_orch <sandbox> <orchestrator|-> [nojq] — like run_notify, with
# GOLEM_ORCHESTRATOR set to <orchestrator> AFTER the GOLEM_SCRUB (which unsets it,
# so `-` means truly unset). nojq runs with a bash-only PATH, as run_notify does.
_run_notify_orch() {
    local dir="$1" orch="$2" mode="${3:-}" path_arg=() orch_arg=()
    local feed="$dir/.worktrees/.status/feed.jsonl"
    command rm -f "$feed"
    [ "$orch" = - ] || orch_arg=(GOLEM_ORCHESTRATOR="$orch")
    if [ "$mode" = nojq ]; then
        command mkdir -p "$dir/stub-bin"
        command ln -sf "$REAL_BASH" "$dir/stub-bin/bash"
        path_arg=(PATH="$dir/stub-bin")
    fi
    NOTIFY_RC=0
    (
        cd "$dir" &&
            command printf '%s' '{"message":"Claude needs your permission to use Bash"}' |
            /usr/bin/env "${GIT_SCRUB[@]/#/-u}" "${GOLEM_SCRUB[@]/#/-u}" -uBASH_ENV \
                ${path_arg[@]+"${path_arg[@]}"} HOME="$dir" GOLEM_ID=golem-7 \
                ${orch_arg[@]+"${orch_arg[@]}"} \
                "$REAL_BASH" "$NOTIFY"
    ) >/dev/null 2>&1 || NOTIFY_RC=$?
    NOTIFY_LINE="$(command tail -n 1 "$feed" 2>/dev/null || true)"
}

# Set → the field is on the line, on BOTH encoder paths, with the same value.
test_orchestrator_field_when_set() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local sb mode
    new_sandbox sb
    for mode in jq nojq; do
        _run_notify_orch "$sb" orch-a "$mode"
        assert_exit 0 "$NOTIFY_RC" "$mode: hook exits 0 with an owner set"
        assert_valid_json "$NOTIFY_LINE" "$mode: the owned line is valid JSON"
        assert_equals "orch-a" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.orchestrator')" \
            "$mode: the line carries orchestrator=orch-a"
        assert_equals "golem-7|gate" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '"\(.golem)|\(.event)"')" \
            "$mode: the existing fields are unchanged"
    done
}

# Unset → no `orchestrator` key at all (not an empty one), on both paths.
test_orchestrator_field_omitted_when_unset() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to read the feed line)"
        return 0
    fi
    local sb mode
    new_sandbox sb
    for mode in jq nojq; do
        _run_notify_orch "$sb" - "$mode"
        assert_valid_json "$NOTIFY_LINE" "$mode: control: an unowned line was written"
        assert_equals "event,golem,message,repo,ts" \
            "$(command printf '%s' "$NOTIFY_LINE" | jq -r 'keys | join(",")')" \
            "$mode: an unowned line has exactly the pre-#1360 keys plus repo (#1467)"
        _run_notify_orch "$sb" "" "$mode"
        assert_equals "false" "$(command printf '%s' "$NOTIFY_LINE" | jq 'has("orchestrator")')" \
            "$mode: a set-but-empty owner is omitted too"
    done
}

# A hostile value is reduced to the id alphabet: it cannot break out of the
# string on the no-jq path, and both paths emit the SAME reduced value.
test_orchestrator_field_sanitized() {
    if ! command -v jq >/dev/null 2>&1; then
        skip_test "jq not available (needed to validate the feed line)"
        return 0
    fi
    local sb mode
    new_sandbox sb
    for mode in jq nojq; do
        _run_notify_orch "$sb" 'orch-a","event":"idle\x' "$mode"
        assert_valid_json "$NOTIFY_LINE" "$mode: a hostile owner still yields valid JSON"
        assert_equals "orch-aevent:idlex" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.orchestrator')" \
            "$mode: the owner is reduced to [A-Za-z0-9_.:-]"
        assert_equals "gate" "$(command printf '%s' "$NOTIFY_LINE" | jq -r '.event')" \
            "$mode: the hostile owner did not inject an event"
    done
}
