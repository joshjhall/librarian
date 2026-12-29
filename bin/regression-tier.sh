#!/usr/bin/env bash
# Weekly regression tier: run one full sweep, or report a red run (issue #1331).
#
# WHY THIS EXISTS. A few gates are mostly regression sweeps — every file in the
# tree re-checked against a rule only a change can break. Per-change runs keep a
# SMOKE subset of each (tests/lib/tier.sh); the FULL sweep runs here, weekly, from
# .github/workflows/regression-tier.yml. A scheduled run notifies nobody in
# particular: no PR carries it and no author waits on it. Left at that, the
# weekly tier would be a gate whose failure reads exactly like its silence — the
# #538/#571 shape this repo keeps filing. So:
#
#   run     refuses to call a sweep green unless it PROVABLY ran full: exit 0,
#           a `[FULL]` tier line (a smoke run must never pass as the weekly
#           sweep), and zero skipped cases (a python-less runner skipping the
#           differential is a red week, not a green one).
#   report  opens a tracking issue for a red run, or comments on the one already
#           open, so the failure lands on the board rather than on an Actions
#           page nobody opens.
#
# ONE TRACKING ISSUE, NOT ONE PER RUN. The issue is found by its EXACT title
# among open issues; a second red week comments on it. Closing the issue (after
# fixing the sweep) re-arms the next red run to open a fresh one.
#
# ALL LOGIC LIVES HERE so tests/validate-test-tiers.sh can execute it with
# stub gates and a stub `gh` — the workflow only passes values in.
#
# Usage:
#   bin/regression-tier.sh run <gate-script>
#   bin/regression-tier.sh report --run-url URL --failed "gate ..." \
#       [--ref REF] [--sha SHA] [--event EVENT]
#
# Exit codes:
#   run:    0 = the sweep ran full and passed; 1 = it failed, skipped, or did
#           not run full; 2 = usage / the gate script is missing
#   report: 0 = the tracking issue was opened or commented — opened UNLABELLED,
#           with a note in its body, if the hard-coded labels were rejected;
#           1 = usage; 2 = gh failed (lookup, comment, or create both with and
#           without labels) — never a silent "reported"
#
# bash-3.2 clean and BSD clean per CLAUDE.md § Runtime policy.
set -uo pipefail

TRACKING_TITLE="Weekly regression tier is red"
TRACKING_LABELS="type/chore,component/tests"

usage() {
    command printf 'usage: %s run <gate-script>\n       %s report --run-url URL --failed "gate ..." [--ref REF] [--sha SHA] [--event EVENT]\n' \
        "${0##*/}" "${0##*/}" >&2
    exit "${1:-1}"
}

# --- run ----------------------------------------------------------------------

cmd_run() {
    [ $# -eq 1 ] || usage 2
    local gate="$1" log rc=0 skipped
    [ -f "$gate" ] || {
        command printf 'ERROR: gate script not found: %s\n' "$gate" >&2
        exit 2
    }
    log="$(command mktemp)"
    # shellcheck disable=SC2064  # expand now: the path is fixed
    trap "command rm -f '$log'" EXIT
    # Clear every narrowing/override input, then force full: the weekly sweep
    # must not inherit a scope from the runner's environment.
    command env -uPREPUSH_CHANGED_FILES -uLIBRARIAN_PREPUSH_FULL LIBRARIAN_TEST_TIER=full \
        bash "$gate" >"$log" 2>&1 || rc=$?
    command cat "$log"

    if [ "$rc" -ne 0 ]; then
        command printf '::error::%s failed (exit %s)\n' "${gate##*/}" "$rc"
        exit 1
    fi
    if ! command grep -E '^\[FULL\] ' "$log" >/dev/null; then
        command printf '::error::%s printed no [FULL] tier line — it did not run the full sweep\n' "${gate##*/}"
        exit 1
    fi
    skipped="$(command sed -n 's/^[[:space:]]*Skipped:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$log" | command tail -n1)"
    if [ -z "$skipped" ]; then
        command printf '::error::%s printed no Skipped: count — cannot prove nothing was skipped\n' "${gate##*/}"
        exit 1
    fi
    if [ "$skipped" -ne 0 ]; then
        command printf '::error::%s skipped %s case(s) — a skipped sweep is not a passed sweep\n' \
            "${gate##*/}" "$skipped"
        exit 1
    fi
    command printf 'regression tier: %s ran full and passed\n' "${gate##*/}"
}

# --- report -------------------------------------------------------------------

# find_tracking_issue [direct] — set TRACKING_EXISTING to the open tracking
# issue's number, or empty if none. Exits 2 on a failed or malformed lookup.
# Sets a global rather than printing, so its exit is not swallowed by a $(...).
#
# The default narrows with --search, which goes through GitHub's eventually
# consistent search index. `direct` skips it and filters the newest open issues
# client-side (list's default order is newest first): use it right after a
# create, when an issue made seconds ago may not be indexed yet.
#
# gh's stderr goes to a file, quoted on failure and never parsed. Newer gh writes
# `hint:` text there on a SUCCESSFUL call, and with no open issue stdout is empty,
# so a merged capture read the hint as the issue number and exited 2, leaving the
# red week unfiled (#1302). A missing temp file must not block the report either.
find_tracking_issue() {
    local found errf err="" rc=0
    errf="$(command mktemp "${TMPDIR:-/tmp}/regression-tier.XXXXXX" 2>/dev/null)" || errf=""
    if [ "${1:-}" = direct ]; then
        set -- --limit 200
    else
        set -- --limit 200 --search "in:title \"$TRACKING_TITLE\""
    fi
    found="$(command gh issue list --state open "$@" --json number,title \
        --jq ".[] | select(.title == \"$TRACKING_TITLE\") | .number" 2>"${errf:-/dev/null}")" || rc=$?
    if [ -n "$errf" ]; then
        err="$(command cat "$errf" 2>/dev/null)" || err=""
        command rm -f "$errf"
    fi
    if [ "$rc" -ne 0 ]; then
        command printf 'ERROR: gh issue list failed (exit %s): %s\n' "$rc" "$found${found:+${err:+ }}$err" >&2
        exit 2
    fi
    found="$(command printf '%s\n' "$found" | command awk 'NF' | command head -n1)"
    case "$found" in
        "") ;;
        *[!0-9]*)
            command printf 'ERROR: unexpected issue lookup output: %s\n' "$found" >&2
            exit 2
            ;;
    esac
    TRACKING_EXISTING="$found"
}

cmd_report() {
    local run_url="" failed="" ref="" sha="" event="" existing out body
    while [ $# -gt 0 ]; do
        case "$1" in
            --run-url)
                [ $# -ge 2 ] || usage
                run_url="$2"
                shift 2
                ;;
            --failed)
                [ $# -ge 2 ] || usage
                failed="$2"
                shift 2
                ;;
            --ref)
                [ $# -ge 2 ] || usage
                ref="$2"
                shift 2
                ;;
            --sha)
                [ $# -ge 2 ] || usage
                sha="$2"
                shift 2
                ;;
            --event)
                [ $# -ge 2 ] || usage
                event="$2"
                shift 2
                ;;
            *) usage ;;
        esac
    done
    [ -n "$run_url" ] || usage
    # An empty --failed would file an issue naming nothing; the workflow computes
    # it from step outcomes, so empty means the caller is broken.
    [ -n "$failed" ] || usage

    command -v gh >/dev/null 2>&1 || {
        command printf 'ERROR: gh not on PATH — cannot report the red regression tier\n' >&2
        exit 2
    }

    body="The weekly regression tier failed.

- Run: ${run_url}
- Failed gate(s): ${failed}
- Ref: ${ref:-unknown} @ ${sha:-unknown}
- Trigger: ${event:-unknown}

These are the FULL sweeps that per-change runs only smoke-test
(\`tests/lib/tier.sh\`, #1331). Reproduce locally with
\`LIBRARIAN_TEST_TIER=full tests/<gate>.sh\`, fix, and close this issue; the
next red run opens a fresh one. A further red run while this stays open is
added below as a comment."

    find_tracking_issue
    existing="$TRACKING_EXISTING"

    if [ -n "$existing" ]; then
        if ! out="$(command gh issue comment "$existing" --body "$body" 2>&1)"; then
            command printf 'ERROR: gh issue comment #%s failed: %s\n' "$existing" "$out" >&2
            exit 2
        fi
        command printf 'commented on tracking issue #%s: %s\n' "$existing" "$out"
    else
        if out="$(command gh issue create --title "$TRACKING_TITLE" \
            --label "$TRACKING_LABELS" --body "$body" 2>&1)"; then
            command printf 'opened tracking issue: %s\n' "$out"
            return 0
        fi
        # An auth or permission failure (bad token, no `issues: write`, issues
        # disabled) fails every create alike, so a retry cannot succeed and a
        # label-shaped message would point the operator at the wrong cause
        # (#1364). Fail loud now, before any label wording is printed. Matched
        # on the whole output (every line, not just the quoted first one), and
        # case-insensitively: a lowercased copy, since bash 3.2 has no ${v,,}
        # (#1378). An error matching none of these still retries, where a miss
        # costs only one redundant call. A rate limit is checked first: GitHub
        # reports its primary and secondary rate limits (and the older "abuse
        # detection" wording for the secondary one) as an HTTP 403 too, but they
        # are transient, so they take the retry path, after a backoff below.
        # Deliberately the broad "rate limit", not "secondary rate limit":
        # narrowing it would send a primary limit to the auth arm, the
        # misattribution this block exists to prevent. "try again" catches the
        # secondary limit's "Please wait a few minutes before you try again"
        # when worded without "rate limit". An auth error that happened to say
        # it would cost one redundant call plus the backoff wait below, then
        # still exit 2: a delayed failure, never a missed one. "try again" earns
        # the backoff only: other transient errors (a 502 "try again later")
        # say it too, so only gh's own "rate limit"/"abuse detection" wording
        # sets rate_limit_named, which is what lets the filed note name one.
        local out_lc rate_limited=0 rate_limit_named=0
        out_lc="$(command printf '%s' "$out" | LC_ALL=C command tr '[:upper:]' '[:lower:]')"
        case "$out_lc" in
            *"rate limit"* | *"abuse detection"*) rate_limited=1 rate_limit_named=1 ;;
            *"try again"*) rate_limited=1 ;;
            *"http 401"* | *"http 403"* | *"bad credentials"* | *"gh auth login"* | \
                *"resource not accessible"* | *"disabled issues"*)
                command printf 'ERROR: gh issue create failed with an auth/permission error (not retried; the labels are not the cause): %s\n' \
                    "$out" >&2
                exit 2
                ;;
        esac
        # The labels are hard-coded; a renamed or deleted label fails the whole
        # create and files NOTHING (#1337). Retry once unlabelled on any other
        # failure — gh's wording for a missing label is not a stable contract to
        # match — and say so in the body, worded as "the labelled create failed"
        # rather than "the labels are missing", since the cause is not parsed.
        # Still loud (exit 2) if the retry fails too.
        # Strip control and invisible format characters before choosing the line
        # (#1365). label_err is quoted into a possibly public issue body and
        # printed in the WARNING/ERROR lines below. Those ERROR lines still print
        # the raw "$out" beside it, so only label_err is sanitized. The cleaning
        # runs before line selection, which then takes the first line holding a
        # visible ASCII character (below). Two passes, because neither tool can
        # do both:
        # (1) tr turns TAB and CR into a space, so the words either side stay
        #     apart. It then deletes the other single-byte C0 controls and DEL,
        #     keeping \n so the first-line selection still works.
        # (2) sed removes the multi-byte characters tr cannot express: the C1
        #     controls (U+0080-009F), the zero-width family (U+200B-200F), word
        #     joiner (U+2060), Arabic letter mark (U+061C), bidi embeddings/
        #     overrides (U+202A-202E), isolates (U+2066-2069), the BOM
        #     (U+FEFF) and the other invisible Cf characters (#1807), such as
        #     soft hyphen (U+00AD) and the tag block (U+E0000-E007F). The
        #     pattern is an alternation of LITERAL UTF-8 bytes built by printf.
        #     It does not use \xNN, which BSD sed reads as text, making the strip
        #     a silent no-op. It is not a bracket class, which matches byte-wise
        #     and can split a character. sed runs under LC_ALL=C so that invalid
        #     UTF-8 cannot make BSD sed fail with "illegal byte sequence". In
        #     valid UTF-8, \302 is always a lead byte, so a C1 match never splits
        #     another character. The same byte set is used by
        #     plugins/workflow/skills/ship-issue/pre-review-gates.sh, which
        #     names every character in it.
        #     sed runs again until the text stops changing. A single pass does
        #     not rescan, so deleting one sequence can rejoin the bytes either
        #     side into another (\342\200 + C1 + \213 leaves U+200B). Each
        #     pass that changes anything makes the text shorter, so the loop
        #     ends.
        #     The variation selectors have their own rule (#1828): U+E0100-E01EF
        #     and any run of two or more go, because a run can encode bytes the
        #     reader never sees. One U+FE00-FE0F that directly follows a visible
        #     character stays, because it can change how an emoji or CJK
        #     character is drawn. They come after the characters above are gone,
        #     so a run split by one of those is still a run.
        #     The fillers print but draw nothing (strip_fill: U+034F, the Hangul
        #     and Khitan fillers, U+17B4-17B5, the Mongolian selectors, U+2800,
        #     U+1D159). By the operator's decision (#1837) they count in a run, in
        #     any mix with the selectors, and one alone stays: real Mongolian,
        #     Korean and braille text has it.
        local label_err strip_mb='' strip_vs strip_ext strip_fill strip_blank b cleaned prev
        for b in 200 201 202 203 204 205 206 207 210 211 212 213 214 215 216 217 \
            220 221 222 223 224 225 226 227 230 231 232 233 234 235 236 237; do
            strip_mb="${strip_mb}$(command printf "\\302\\${b}")|"
        done
        strip_mb="${strip_mb}$(command printf '\342\200\213|\342\200\214|\342\200\215|\342\200\216|\342\200\217|')"
        strip_mb="${strip_mb}$(command printf '\342\200\252|\342\200\253|\342\200\254|\342\200\255|\342\200\256|')"
        strip_mb="${strip_mb}$(command printf '\342\201\246|\342\201\247|\342\201\250|\342\201\251|\357\273\277')"
        strip_mb="${strip_mb}$(command printf '|\330\234|\342\201\240')"
        strip_mb="${strip_mb}$(command printf '|\302\255|\341\240\216|\342\201\241|\342\201\242|\342\201\243|\342\201\244')"
        strip_mb="${strip_mb}$(command printf '|\342\201\252|\342\201\253|\342\201\254|\342\201\255|\342\201\256|\342\201\257')"
        strip_mb="${strip_mb}$(command printf '|\357\277\271|\357\277\272|\357\277\273')"
        strip_mb="${strip_mb}$(command printf '|\360\233\262\240|\360\233\262\241|\360\233\262\242|\360\233\262\243')"
        strip_mb="${strip_mb}$(command printf '|\360\235\205\263|\360\235\205\264|\360\235\205\265|\360\235\205\266')"
        strip_mb="${strip_mb}$(command printf '|\360\235\205\267|\360\235\205\270|\360\235\205\271|\360\235\205\272')"
        strip_mb="${strip_mb}$(command printf '|\363\240(\200|\201)(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217')"
        strip_mb="${strip_mb}$(command printf '|\220|\221|\222|\223|\224|\225|\226|\227|\230|\231|\232|\233|\234|\235|\236|\237')"
        strip_mb="${strip_mb}$(command printf '|\240|\241|\242|\243|\244|\245|\246|\247|\250|\251|\252|\253|\254|\255|\256|\257')"
        strip_mb="${strip_mb}$(command printf '|\260|\261|\262|\263|\264|\265|\266|\267|\270|\271|\272|\273|\274|\275|\276|\277)')"
        strip_vs="$(command printf '\357\270(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217)')"
        strip_ext="$(command printf '\363\240((\204|\205|\206|\207)(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\213|\214|\215|\216|\217')"
        strip_ext="${strip_ext}$(command printf '|\220|\221|\222|\223|\224|\225|\226|\227|\230|\231|\232|\233|\234|\235|\236|\237')"
        strip_ext="${strip_ext}$(command printf '|\240|\241|\242|\243|\244|\245|\246|\247|\250|\251|\252|\253|\254|\255|\256|\257)')"
        strip_ext="${strip_ext}$(command printf '|(\204|\205|\206)(\260|\261|\262|\263|\264|\265|\266|\267|\270|\271|\272|\273|\274|\275|\276|\277))')"
        strip_blank="$(command printf '^|[[:blank:]]|\302\240|\341\232\200|\342\201\237|\343\200\200')"
        strip_blank="${strip_blank}$(command printf '|\342\200(\200|\201|\202|\203|\204|\205|\206|\207|\210|\211|\212|\250|\251|\257)')"
        strip_fill="$(command printf '\315\217|\341\205(\237|\240)|\341\236(\264|\265)|\341\240(\213|\214|\215|\217)|\342\240\200|\343\205\244|\357\276\240|\360\226\277\244|\360\235\205\231')"
        cleaned="$(command printf '%s\n' "$out" |
            LC_ALL=C command tr '\011\015' '  ' |
            LC_ALL=C command tr -d '\000-\010\013\014\016-\037\177')"
        prev=''
        while [ "$cleaned" != "$prev" ]; do
            prev="$cleaned"
            cleaned="$(command printf '%s\n' "$prev" |
                LC_ALL=C command sed -E -e ':a' -e "s/(${strip_mb})//g" -e 'ta' \
                    -e "s/(${strip_vs}|${strip_ext}|${strip_fill}){2,}//g" -e "s/${strip_ext}//g" \
                    -e "s/(${strip_blank})${strip_vs}/\\1/g")"
        done
        # Take the first line holding a visible ASCII character, not merely the
        # first non-blank one: awk 'NF' treats only space/tab/newline as blank,
        # so a line of a kept invisible character (NBSP, other Unicode spaces)
        # would win over the real error and quote as an empty-looking span. gh's
        # errors are ASCII text, so a line without any is never the message.
        label_err="$(command printf '%s\n' "$cleaned" | LC_ALL=C command awk '/[!-~]/' | command head -n1)"
        # gh failed, so it said something. If no such line is left (all of it
        # stripped or invisible, or a strip stage failed and emptied the text),
        # quote a placeholder rather than an empty span that reads as "no error".
        [ -n "$label_err" ] || label_err='(no printable text in gh error)'
        # This lands in a possibly public issue body: one line, bounded length.
        # ${v:0:N} counts characters under a UTF-8 locale; the runner's locale is
        # not forced, so under C/POSIX it counts bytes and may split a multibyte
        # character. Cosmetic only: the cap exists to bound size, not to parse.
        [ "${#label_err}" -le 200 ] || label_err="${label_err:0:200}..."
        # Quoted inside a code span in the body, so a stray @name or markdown in
        # gh's text renders inert; a backtick would close the span early.
        local tick='`' quote="'"
        label_err="${label_err//$tick/$quote}"
        # Announce the failed create BEFORE the re-check: a failing re-check
        # exits 2 from inside find_tracking_issue, and the create error (the
        # first failure, and likely the cause) must already be in the log.
        command printf 'WARNING: gh issue create with labels %s failed (%s)\n' \
            "$TRACKING_LABELS" "$label_err" >&2
        # Inside a rate-limit window an immediate retry almost certainly fails
        # too, and the red week goes unfiled (#1378). Wait first, on this path
        # only, and before the re-check, which is an API call as well. Bounded:
        # REGRESSION_TIER_RATELIMIT_WAIT seconds (default 60 when unset, capped
        # at 300; a set-but-empty or non-integer value warns and falls back to
        # the default, since refusing would file nothing). Retry-After is not
        # honoured because gh does not print response headers in its error
        # text, so there is nothing to read. One wait only, by design: a limit
        # that outlasts it fails the retry, which exits 2 quoting both errors.
        if [ "$rate_limited" = 1 ]; then
            local wait="${REGRESSION_TIER_RATELIMIT_WAIT-60}"
            case "$wait" in
                '' | *[!0-9]*)
                    command printf 'WARNING: REGRESSION_TIER_RATELIMIT_WAIT=%s is not a whole number of seconds; using 60\n' \
                        "$wait" >&2
                    wait=60
                    ;;
            esac
            # Strip leading zeros (0900 is decimal, not octal), then cap by
            # length before comparing, so a huge digit run cannot overflow.
            while [ "${#wait}" -gt 1 ] && [ "${wait#0}" != "$wait" ]; do wait="${wait#0}"; done
            if [ "${#wait}" -gt 3 ] || [ "$wait" -gt 300 ]; then wait=300; fi
            command printf 'WARNING: rate limited; waiting %ss before retrying\n' "$wait" >&2
            command sleep "$wait"
        fi
        # A failure reported AFTER the server created the issue (a timeout on the
        # response) would make the retry a duplicate, so look again first; if it
        # landed, comment there instead of opening a second one. `direct`, since
        # the search index may not have caught up with a seconds-old issue.
        find_tracking_issue direct
        if [ -n "$TRACKING_EXISTING" ]; then
            command printf 'WARNING: #%s exists despite the failed create; commenting instead\n' \
                "$TRACKING_EXISTING" >&2
            if ! out="$(command gh issue comment "$TRACKING_EXISTING" --body "$body" 2>&1)"; then
                command printf 'ERROR: gh issue comment #%s failed: %s\n' "$TRACKING_EXISTING" "$out" >&2
                exit 2
            fi
            command printf 'commented on tracking issue #%s: %s\n' "$TRACKING_EXISTING" "$out"
            return 0
        fi
        command printf 'WARNING: no tracking issue landed; retrying unlabelled\n' >&2
        # The note's advice follows the cause: a rate limit says nothing about
        # the labels, so it must not send the reader to re-create one (#1378).
        # Only a NAMED rate limit gets that note; a bare "try again" is an
        # unknown cause, so it keeps the neutral #1337 wording below.
        if [ "$rate_limit_named" = 1 ]; then
            body="${body}

> Note: creating this issue with labels \`${TRACKING_LABELS}\` hit a GitHub
> rate limit (gh: \`${label_err}\`), so it was opened unlabelled. The labels are
> likely fine; label this issue by hand."
        else
            body="${body}

> Note: creating this issue with labels \`${TRACKING_LABELS}\` failed
> (gh: \`${label_err}\`), so it was opened unlabelled. If a label was renamed or
> deleted, re-create it; either way, label this issue by hand."
        fi
        if ! out="$(command gh issue create --title "$TRACKING_TITLE" \
            --body "$body" 2>&1)"; then
            command printf 'ERROR: gh issue create failed twice (with and without labels); first error: %s; retry error: %s\n' \
                "$label_err" "$out" >&2
            exit 2
        fi
        command printf 'opened tracking issue (unlabelled): %s\n' "$out"
    fi
}

[ $# -ge 1 ] || usage
sub="$1"
shift
case "$sub" in
    run) cmd_run "$@" ;;
    report) cmd_report "$@" ;;
    *) usage ;;
esac
