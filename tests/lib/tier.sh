# shellcheck shell=bash
# Test tiers: smoke vs full (issue #1331).
#
# A few gates spend most of their time on REGRESSION SWEEPS — re-checking every
# file in the tree against a rule that only a change can break. Those sweeps are
# the `full` tier; each such gate also has a `smoke` subset that keeps
# everything a change can affect: the gate's own negative fixtures (its
# self-proof), the files that changed, and a fixed canary set so a smoke run is
# never vacuous on a docs-only change. The full sweep runs weekly in
# .github/workflows/regression-tier.yml, and on every run that is not smoke.
#
# RESOLUTION (first match wins):
#   LIBRARIAN_TEST_TIER not in {"", smoke, full}   -> FATAL, exit 2 (a typo must
#                                                     never silently become smoke)
#   LIBRARIAN_PREPUSH_FULL=1                       -> full
#   LIBRARIAN_TEST_TIER=full                       -> full
#   LIBRARIAN_TEST_TIER=smoke                      -> smoke
#   PREPUSH_CHANGED_FILES set (a narrowed run-all) -> smoke
#   otherwise                                      -> full
#
# So `just test`, a bare `run-all.sh`, and every full CI run stay FULL. Smoke
# goes to the narrowed pre-push run and, with CI tiering on (#1329), to a
# narrowed PR leg. Either way the merge head's full run, main, and release
# tags run every sweep.
#
# FAIL OPEN, ALWAYS TOWARD MORE. Smoke may only ever run LESS than full when it
# knows what changed: a PREPUSH_CHANGED_FILES naming an unreadable list
# escalates to full, and a gate escalates to full when a changed path is one of
# its own SUBJECTS (tier_escalate_on) — a scanner change is diffed over the
# whole corpus, never over itself.
#
# PREPUSH_CHANGED_FILES is a PATH to a newline-separated, repo-relative list
# (exported by tests/run-all.sh when it narrows) — not the list itself.
#
# SOURCED, never executed. bash-3.2 clean (CLAUDE.md § Runtime policy).

# tier_resolve — set TEST_TIER (smoke|full) and TIER_REASON. Returns 2, with a
# FATAL line on stderr, on an unknown LIBRARIAN_TEST_TIER.
tier_resolve() {
    TEST_TIER=full
    TIER_REASON="default (not a narrowed run)"
    case "${LIBRARIAN_TEST_TIER:-}" in
        "" | smoke | full) ;;
        *)
            command printf 'FATAL: LIBRARIAN_TEST_TIER must be "smoke" or "full", got "%s"\n' \
                "$LIBRARIAN_TEST_TIER" >&2
            return 2
            ;;
    esac
    if [ "${LIBRARIAN_PREPUSH_FULL:-}" = 1 ]; then
        TIER_REASON="LIBRARIAN_PREPUSH_FULL=1"
    elif [ "${LIBRARIAN_TEST_TIER:-}" = full ]; then
        TIER_REASON="LIBRARIAN_TEST_TIER=full"
    elif [ "${LIBRARIAN_TEST_TIER:-}" = smoke ]; then
        TEST_TIER=smoke
        TIER_REASON="LIBRARIAN_TEST_TIER=smoke"
    elif [ -n "${PREPUSH_CHANGED_FILES:-}" ]; then
        TEST_TIER=smoke
        TIER_REASON="narrowed run (PREPUSH_CHANGED_FILES)"
    fi
    if [ "$TEST_TIER" = smoke ] && [ -n "${PREPUSH_CHANGED_FILES:-}" ] &&
        [ ! -r "$PREPUSH_CHANGED_FILES" ]; then
        TEST_TIER=full
        TIER_REASON="changed-file list unreadable ($PREPUSH_CHANGED_FILES) — failing open to full"
    fi
    return 0
}

# tier_changed_files — the changed, repo-relative paths, one per line. Empty when
# no list is set (an explicit LIBRARIAN_TEST_TIER=smoke: canaries only).
tier_changed_files() {
    [ -n "${PREPUSH_CHANGED_FILES:-}" ] && [ -r "$PREPUSH_CHANGED_FILES" ] || return 0
    command awk 'NF' "$PREPUSH_CHANGED_FILES"
}

# tier_escalate_on <glob>... — in smoke, escalate to full when any changed path
# matches one of the case-globs (`*` crosses `/`). These are the gate's SUBJECTS:
# a change to the thing the sweep exercises needs the whole sweep.
tier_escalate_on() {
    [ "$TEST_TIER" = smoke ] || return 0
    local f g
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        for g in "$@"; do
            # shellcheck disable=SC2254  # $g is a glob on purpose
            case "$f" in
                $g)
                    TEST_TIER=full
                    TIER_REASON="changed subject $f — escalated to full"
                    return 0
                    ;;
            esac
        done
    done <<EOF
$(tier_changed_files)
EOF
    return 0
}

# tier_smoke_corpus <root> <corpus> <canary>... — the smoke subset of an
# absolute-path corpus: entries whose repo-relative path changed, plus the
# canaries. A canary missing from the corpus is recorded in TIER_MISSING_CANARIES
# (the gate asserts it empty), so a renamed canary fails loud instead of
# quietly shrinking smoke to the changed files.
#
# Sets TIER_SCOPED (the subset, newline-separated); call it directly, NOT in a
# $(...) subshell, or TIER_MISSING_CANARIES is lost.
tier_smoke_corpus() {
    local root="$1" corpus="$2" f rel c changed
    shift 2
    TIER_SCOPED=""
    TIER_MISSING_CANARIES=""
    changed="$(tier_changed_files)"
    for c in "$@"; do
        case "
$corpus
" in
            *"
$root/$c
"*) ;;
            *) TIER_MISSING_CANARIES="$TIER_MISSING_CANARIES$c " ;;
        esac
    done
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        rel="${f#"$root"/}"
        case " $* " in
            *" $rel "*)
                TIER_SCOPED="$TIER_SCOPED$f
"
                continue
                ;;
        esac
        case "
$changed
" in
            *"
$rel
"*)
                TIER_SCOPED="$TIER_SCOPED$f
"
                ;;
        esac
    done <<EOF
$corpus
EOF
}

# tier_note <gate> <what smoke skipped> — one visible line, so a smoke run is
# never mistaken for a full pass (the same posture as narrow_scope_note).
tier_note() {
    if [ "$TEST_TIER" = smoke ]; then
        command printf '[SMOKE] %s: %s — %s; the full sweep runs weekly (regression-tier.yml) and in CI\n' \
            "$1" "$2" "$TIER_REASON"
    else
        command printf '[FULL] %s: %s\n' "$1" "$TIER_REASON"
    fi
}
