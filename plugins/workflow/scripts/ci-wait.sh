#!/usr/bin/env bash
# ci-wait — the bounded CI-wait POLL LOOP for ship-issue, as one plain command.
#
# Issue #1244. ci-monitor-protocol.md told the caller to "poll `gh pr checks`
# every 30 s, calling ci-wait-timeout.sh each poll" and left the loop to the
# reader. The natural loop reads the check state into a variable — `s=$(gh pr
# checks …)` — and a worktree-isolated session REFUSES a command substitution
# (next-issue/worktree-safe-recipes.md). Golems always run isolated, so they
# improvised `gh pr checks N --watch`, which is accepted but UNBOUNDED: it never
# calls ci-wait-timeout.sh, dropping the ceiling #588 mechanized after #327's
# three wedged golems. Moving the loop in here makes the recipe a single literal
# command the harness can verify, and puts the bound in code rather than in a
# loop every caller has to write correctly.
#
# Division of labour, deliberately unchanged from #588: ci-wait-timeout.sh stays
# the ONLY source of the continue/extend/checkpoint/stop verdict. This file owns
# the clock and the poll; it calls the sibling every poll and never re-derives
# the threshold arithmetic (tests/validate-ci-wait.sh pins that it calls it).
#
# Usage:
#   ci-wait.sh <pr> --level L [--elapsed-min N] [--extensions-used K]
#              [--interval S] [--repo OWNER/NAME] [--require-checks-api]
#              [--expect-head SHA] [--require-check NAME]...
#              [--ignore-check NAME]...
#              [--allow-unverified-required] [--platform gh|glab]
#
#   On a GitLab remote (or --platform glab) this execs ci-wait-gitlab.sh with
#   the same arguments (#1450; ci-wait-platform.sh). Flags and declarations with
#   no GitLab meaning (--require-check, --ignore-check, --repo, ...) exit 2 there.
#   --elapsed-min / --extensions-used resume an earlier wait (after an L1-L2
#   checkpoint "Extend", re-invoke with the values this script printed).
#   --interval defaults to 30 s.
#   --expect-head is the 40-hex SHA the caller just pushed (#1271): until the
#   PR's head IS that commit, every poll is pending (see "Head pinning" below).
#   --require-check names a check that must be LISTED before a pass counts
#   (repeatable; see "Same head after a rerun" below).
#   --ignore-check names a check whose result does not count (repeatable; see
#   "Tiered CI" below).
#   --allow-unverified-required lets the Actions fallback judge a wait that
#   declared required checks it cannot see (#1347; refused by default).
#
# Stdout: `key=value` lines, read bare (worktree-safe-recipes.md Pattern 1):
#   result           pass | fail | pending | conflict
#   verdict          the last ci-wait-timeout.sh verdict (or `-` when CI
#                    resolved before any timing decision was needed)
#   elapsed_min      cumulative minutes, including any --elapsed-min carried in
#   extensions_used  K after any auto-granted (L3-L4) extensions
#   ceiling_min      the hard cap ci-wait-timeout.sh reported
#   source           checks | actions — which API decided `result` (below)
#   head             the PR head SHA `result` was computed for — compare it
#                    with the SHA you merge (`gh pr merge --match-head-commit`)
#   required_verified  1 — the checks API, which sees check names, decided
#                    this result (on a pass, every declared check was listed;
#                    on a pending one it may still be missing);
#                    0 — the Actions fallback decided it, so the declared
#                    checks were NOT seen (only reachable with
#                    --allow-unverified-required); `-` — none were declared.
#                    Never merge on 0 as if the gate had passed.
#
# Exit codes — each one a distinct next action for the caller:
#   0  CI passed             -> proceed to the review loop
#   1  a check failed        -> triage (ci-monitor-protocol.md § c)
#   2  usage error
#   3  gh/timeout helper failed — fail loud; NEVER read as a pass.
#      Also: a declared required check under the PAT Actions fallback
#      (#1347) — deterministic for the token, so a retry cannot pass;
#      use a token that can read checks, or --allow-unverified-required
#   5  the PR conflicts with its base -> rebase, push, re-wait on the new head
#      (#1642; see "Base conflict" below)
#   8  checkpoint (L1-L2)    -> ask the human: cut short, or extend by
#                               re-invoking with --extensions-used K+1
#                               (8 mirrors `gh pr checks`' own "pending" code)
#   9  stop: still pending at the ceiling -> completion summary, CI-pending note
#
# What counts as pending: any check in bucket `pending`, AND an EMPTY check list.
# A PR whose workflows have not registered yet reports zero checks; reading that
# as green would merge on CI that never ran — silence reading as a pass.
#
# Base conflict (#1642). A PR that conflicts with its base gets no
# `pull_request` run at all, so its checks stay unregistered and the wait cannot
# end. Every pending poll whose head is the one waited on therefore also reads
# the PR's `mergeable`; two conflicting reads in a row are exit 5. UNKNOWN is
# GitHub still computing and keeps polling. A pass or a fail is reported as such:
# the conflict is asked about only while waiting. Rules: pr-conflict.sh.
#
# Head pinning (#1271). Right after a push, GitHub's PR head can still name the
# PREVIOUS commit, and `gh pr checks` then reports that commit's green checks:
# a pass at elapsed 0, for a commit nobody is about to merge. Reading the PR's
# headRefOid cannot see this — it is stale in the same way — so only the caller,
# which knows what it pushed, can: with --expect-head, any other head is
# pending (still bounded by the ceiling, so a SHA that never arrives ends at
# exit 8/9, never 0). Every checks read is also bracketed by two headRefOid
# reads; a head that moved between them is pending, since the state may
# describe either commit. `head=` names the commit the verdict covers.
#
# Same head after a rerun (#1338). `gh run rerun --failed` leaves the head
# alone, so head pinning cannot help: `gh pr checks` lists the attempt-1 jobs
# carried over green while the rerun job — and any aggregate gate that `needs:`
# it — has not been created yet. That list reduces to pass at elapsed 0. Two
# guards: (1) a checks-mode pass is cross-checked against the head's GitHub
# Actions runs, latest per workflow — a rerun puts its run back to queued at
# once, so any unfinished run turns the pass into pending. Zero runs adds no
# information (CI may be external) and keeps the pass; a cross-check that could
# not be read, or a full page, is exit 3. (2) --require-check NAME (or
# LIBRARIAN_CI_WAIT_REQUIRED_CHECKS, comma-separated): a named check that is
# not listed is pending, never pass. The Actions fallback cannot see job names,
# so a declared gate there FAILS CLOSED (#1347): exit 3 at the switch, before any
# run is read — the switch is sticky, so the gate can never become verifiable in
# this invocation and waiting out CI first would only spend the budget. Reporting
# it on stderr alone (the #1338 shape) let a caller reading only the exit code
# and stdout treat an unchecked gate as passed. --allow-unverified-required (or
# the env below) restores judging by runs, and the result then carries
# required_verified=0 so the gap is on stdout, not just stderr.
#
# Tiered CI (#1329). A repo that narrows PR runs makes its aggregate Merge gate
# RED on every narrowed run, by design: only a full run may satisfy the required
# check. To a review cycle that red is not a failure, so the caller names it
# with --ignore-check (or LIBRARIAN_CI_WAIT_IGNORED_CHECKS) and the waiter
# judges the rest. Names match EXACTLY, never as substrings, so "Merge" cannot
# excuse "Merge gate". An ignored check is still pending until the others
# settle; it is merely not allowed to fail the wait. In the Actions fallback, a
# FAILED run is excused only when it has at least one failing job and every
# failing job is ignored: a run that failed with no failing job (a startup
# failure) is not excusable. A name both required and ignored is a usage error.
#
# Fine-grained PAT fallback (#1272): `gh pr checks` needs `checks=read`, which
# GitHub grants only to GitHub Apps — a fine-grained PAT can never hold it, so
# every poll answered "Resource not accessible by personal access token" and the
# wait died at exit 3. On exactly that answer the waiter switches to the GitHub
# Actions runs for the PR's head commit (`Actions: Read` suffices), re-resolving
# the head SHA EVERY poll so a push mid-wait is never judged by a stale commit's
# runs. The switch is sticky for the rest of this invocation (the token cannot
# gain the permission mid-wait) and is announced once on stderr, because Actions
# runs do NOT cover commit statuses or third-party app checks. Any other gh
# error — a 502, a rate-limit 403, a hang — still fails loud. Repos that gate
# on external checks opt out with --require-checks-api (or the env below).
#
# Env: LIBRARIAN_CI_WAIT_POLL_TIMEOUT — seconds one `gh` call may take
#   (default 60); a call past it fails loud (exit 3).
#   LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API=1 — same as --require-checks-api.
#   LIBRARIAN_CI_WAIT_REQUIRED_CHECKS=a,b — same as --require-check a
#   --require-check b (added to any flags given).
#   LIBRARIAN_CI_WAIT_IGNORED_CHECKS=a,b — same, for --ignore-check.
#   LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=1 — same as
#   --allow-unverified-required.
#
# Repo config (#1342): <git toplevel of cwd>/.claude/ci-wait.yml, unless --repo
# names a repository (the file describes this checkout, not that one).
#   required_checks: A, B — declared like LIBRARIAN_CI_WAIT_REQUIRED_CHECKS, each
#     announced on stderr. A file name the caller ignores is DROPPED with a note
#     (a tiered review wait, #1329), not the usage error a flag/env name gets.
#   allow_unverified_required: true|false (default false) — the #1347 opt-in for
#     the file's OWN names only; a flag/env name still needs the flag/env opt-in.
#   An empty value or a YAML list form is a usage error, never "nothing declared".
#   A file that exists but cannot be read, or a git failure other than "not a
#   git repository" while locating it, is exit 3 — it could hide a declaration.
#   So without --repo the lookup needs a working git checkout: git missing from
#   PATH or a refused one (dubious ownership) is exit 3. That adds no failure:
#   `gh pr checks` without --repo needs the same checkout and fails there too
#   (measured 2026-12-17, #1404). With --repo neither needs git. A bare repo or
#   a cwd inside .git is "no file", not a failure. Quoted file lines and git
#   errors are stripped of control characters and bounded (excerpt, below).
#
# Runtime: bash-3.2 clean, no GNU-only flags, coreutils via `command`. `gh` is
# called by name so a test can stub it on PATH.
set -euo pipefail

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMEOUT_HELPER="$SCRIPT_DIR/ci-wait-timeout.sh"
# shellcheck source=./bounded-run.sh
. "$SCRIPT_DIR/bounded-run.sh"
# shellcheck source=./pr-conflict.sh
. "$SCRIPT_DIR/pr-conflict.sh"
# shellcheck source=./librarian-config-env.sh
. "$SCRIPT_DIR/librarian-config-env.sh" || exit 3

# Each `gh` call is bounded too. Bounding only the LOOP would leave one hung
# network call able to wedge the wait forever — the unbounded shape this script
# exists to remove, one level down. Override for a slow API host.
POLL_TIMEOUT_SECS="${LIBRARIAN_CI_WAIT_POLL_TIMEOUT:-60}"

USAGE="Usage: ci-wait.sh <pr> --level L [--elapsed-min N] [--extensions-used K]
                  [--interval S] [--repo OWNER/NAME] [--require-checks-api]
                  [--expect-head SHA] [--require-check NAME]...
                  [--ignore-check NAME]...
                  [--allow-unverified-required] [--platform gh|glab]
env: LIBRARIAN_CI_WAIT_TIMEOUT, LIBRARIAN_CI_WAIT_MAX_EXTENSIONS
     (read by ci-wait-timeout.sh), LIBRARIAN_CI_WAIT_POLL_TIMEOUT,
     LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API, LIBRARIAN_CI_WAIT_REQUIRED_CHECKS,
     LIBRARIAN_CI_WAIT_IGNORED_CHECKS, LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED"

# Messages quote bytes this script does not control: a .claude/ci-wait.yml line
# comes from the PR branch, git's stderr names paths (#1404). A terminal escape
# there would reach the operator's terminal or an agent transcript. EXCERPT_CTL
# holds, as literal byte strings, every C0 control but TAB/LF/CR, DEL, the
# UTF-8 C1 controls, and the zero-width/bidi/isolate/BOM set #1390 strips, with
# U+061C and U+2060 (#1024) and the other invisible Cf characters (#1807): soft
# hyphen, the tag block and the rest that _PRESCAN_BIDI_BYTES in
# ../skills/ship-issue/pre-review-gates.sh names. Pure
# bash on purpose: no tr/sed that a stripped PATH could remove, no bracket class
# whose meaning moves with the locale. A RAW 8-bit C1 byte (a lone 0x9B) is
# deliberately not listed: under LC_ALL=C bash matches bytes, and 0x80-0x9F are
# also UTF-8 continuation bytes, so it would corrupt valid text (this file's own
# em-dash is \342\200\224). UTF-8 terminals do not honour a lone one.
EXCERPT_CTL=()
# Assigned by `printf -v`, which shellcheck (CI's apt build) cannot see through `command`.
_c=""
for _o in 001 002 003 004 005 006 007 010 013 014 016 017 020 021 022 023 \
    024 025 026 027 030 031 032 033 034 035 036 037 177; do
    # shellcheck disable=SC2059 # the format IS the octal escape being built
    command printf -v _c "\\$_o"
    EXCERPT_CTL+=("$_c")
done
for _o in 200 201 202 203 204 205 206 207 210 211 212 213 214 215 216 217 \
    220 221 222 223 224 225 226 227 230 231 232 233 234 235 236 237; do
    # shellcheck disable=SC2059 # as above: a UTF-8 C1 control, \302 + byte
    command printf -v _c "\\302\\$_o"
    EXCERPT_CTL+=("$_c")
done
for _o in '\342\200\213' '\342\200\214' '\342\200\215' '\342\200\216' \
    '\342\200\217' '\342\200\252' '\342\200\253' '\342\200\254' '\342\200\255' \
    '\342\200\256' '\342\201\246' '\342\201\247' '\342\201\250' '\342\201\251' \
    '\357\273\277' '\330\234' '\342\201\240' \
    '\302\255' '\341\240\216' '\342\201\241' '\342\201\242' '\342\201\243' \
    '\342\201\244' '\342\201\252' '\342\201\253' '\342\201\254' '\342\201\255' \
    '\342\201\256' '\342\201\257' '\357\277\271' '\357\277\272' '\357\277\273' \
    '\360\233\262\240' '\360\233\262\241' '\360\233\262\242' '\360\233\262\243' \
    '\360\235\205\263' '\360\235\205\264' '\360\235\205\265' '\360\235\205\266' \
    '\360\235\205\267' '\360\235\205\270' '\360\235\205\271' '\360\235\205\272' \
    '\363\240\200\'2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7} \
    '\363\240\201\'2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7}; do
    # shellcheck disable=SC2059 # as above: an invisible format character
    command printf -v _c "$_o"
    EXCERPT_CTL+=("$_c")
done
# The variation selectors (#1828), for safe_text's rule: EXCERPT_VS is
# U+FE00-FE0F, EXCERPT_VS_EXT is U+E0100-E01EF. EXCERPT_BLANK holds the Unicode
# spaces, which are not a visible character for a selector to follow. EXCERPT_FILLER
# holds the characters that print but draw nothing (#1837): U+034F, the Hangul and
# Khitan fillers, U+17B4-17B5, the Mongolian selectors, U+2800 and U+1D159.
EXCERPT_VS=()
EXCERPT_VS_EXT=()
EXCERPT_BLANK=()
EXCERPT_FILLER=()
for _o in 2{0,1}{0,1,2,3,4,5,6,7}; do
    # shellcheck disable=SC2059 # as above
    command printf -v _c "\\357\\270\\$_o"
    EXCERPT_VS+=("$_c")
done
for _o in 20{4,5,6}'\'2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7} \
    '207\'2{0,1,2,3,4,5}{0,1,2,3,4,5,6,7}; do
    # shellcheck disable=SC2059 # as above
    command printf -v _c "\\363\\240\\$_o"
    EXCERPT_VS_EXT+=("$_c")
done
for _o in '\302\240' '\341\232\200' '\342\201\237' '\343\200\200' \
    '\342\200\'2{00,01,02,03,04,05,06,07,10,11,12,50,51,57}; do
    # shellcheck disable=SC2059 # as above
    command printf -v _c "$_o"
    EXCERPT_BLANK+=("$_c")
done
for _o in '\315\217' '\341\205\237' '\341\205\240' '\341\236\264' '\341\236\265' \
    '\341\240\213' '\341\240\214' '\341\240\215' '\341\240\217' '\342\240\200' \
    '\343\205\244' '\357\276\240' '\360\226\277\244' '\360\235\205\231'; do
    # shellcheck disable=SC2059 # as above
    command printf -v _c "$_o"
    EXCERPT_FILLER+=("$_c")
done
unset _o _c

# safe_text TEXT — TAB/LF/CR become a space (one line, words kept apart); every
# EXCERPT_CTL sequence becomes `?`, so the reader sees something was there.
# Replacing, never deleting: a deletion can rejoin the bytes either side into a
# new sequence (#1390's rescan loop); a `?` cannot.
#
# A variation selector becomes `?` too (#1828), alone if it is U+E0100-E01EF and
# always in a run of two or more, which can encode bytes the reader never sees. ONE
# U+FE00-FE0F that directly follows a visible character STAYS: it can change how an
# emoji or CJK character is drawn, and a check may be named with one. By the
# operator's decision (#1837) a filler counts in a run too, in any mix with the
# selectors, and ONE alone STAYS: real Mongolian, Korean and braille text has it. Each
# is judged on the text as given, so the `?` of a replaced character is not a visible
# one.
# Until the end the replaced characters are held as control bytes, which cannot be
# in the text by then: $ctl for a listed one, $ext for U+E0100-E01EF. A selector is
# $vs, a letter for its place in `all`, then $end, and a filler is the same with $fill
# for $vs. $hid in place of either marks one to replace, and $blank follows a space
# that a selector cannot attach to. Whole-string replacements only: a loop over the
# selectors is quadratic, and this text can come from a PR branch.
safe_text() {
    local s="$1" c i mark letters=abcdefghijklmnopABCDEFGHIJKLMN
    local all=("${EXCERPT_VS[@]}" "${EXCERPT_FILLER[@]}")
    local ctl=$'\002' ext=$'\003' vs=$'\004' end=$'\005' hid=$'\006' blank=$'\007' fill=$'\010'
    s="${s//$'\t'/ }"
    s="${s//$'\n'/ }"
    s="${s//$'\r'/ }"
    for c in "${EXCERPT_CTL[@]}"; do
        s="${s//"$c"/$ctl}"
    done
    for c in "${EXCERPT_VS_EXT[@]}"; do
        s="${s//"$c"/$ext}"
    done
    mark="$vs"
    for i in "${!all[@]}"; do
        [ "$i" -lt "${#EXCERPT_VS[@]}" ] || mark="$fill"
        c="$mark${letters:i:1}$end"
        s="${s//"${all[i]}"/$c}"
    done
    case "$s" in
        *"$end"*)
            for c in "${EXCERPT_BLANK[@]}"; do
                s="${s//"$c"/$c$blank}"
            done
            # A selector after nothing, after no visible character, or after another.
            case "$s" in "$vs"*) s="$hid${s#?}" ;; esac
            for c in ' ' "$ctl" "$ext" "$blank" "$end"; do
                s="${s//"$c$vs"/$c$hid}"
            done
            s="${s//"$blank"/}"
            # A filler is hidden only after another member of a run.
            for c in "$ext" "$end"; do
                s="${s//"$c$fill"/$c$hid}"
            done
            # The first of a run, then each member as `?` or as itself.
            for i in "${!all[@]}"; do
                c="${letters:i:1}$end"
                for mark in "$vs" "$fill"; do
                    s="${s//"$mark$c$hid"/$hid$c$hid}"
                    s="${s//"$mark$c$ext"/$hid$c$ext}"
                done
            done
            for i in "${!all[@]}"; do
                c="${letters:i:1}$end"
                s="${s//"$hid$c"/?}"
                s="${s//"$vs$c"/${all[i]}}"
                s="${s//"$fill$c"/${all[i]}}"
            done
            ;;
    esac
    for c in "$ctl" "$ext"; do
        s="${s//"$c"/?}"
    done
    command printf '%s' "$s"
}

# excerpt TEXT [MAX] — safe_text, bounded to MAX characters (default 200) with
# `...` marking the cut: a quoted line or git error is evidence, not a dump.
excerpt() {
    local s max="${2:-200}"
    # Cut first, so an oversized line costs nothing: safe_text puts one character for
    # one, of at most 4 bytes, which is what a C locale counts.
    s="$(safe_text "${1:0:max*4+8}")"
    [ "${#s}" -le "$max" ] || s="${s:0:max}..."
    command printf '%s' "$s"
}

die_usage() {
    command printf 'ci-wait: %s\n%s\n' "$(safe_text "$1")" "$USAGE" >&2
    exit 2
}

is_nonneg_int() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

# is_sha <s> — a full 40-char lowercase hex commit SHA.
is_sha() {
    case "$1" in
        '' | *[!0-9a-f]*) return 1 ;;
    esac
    [ "${#1}" -eq 40 ]
}

# GitLab remote: hand off to ci-wait-gitlab.sh before any GitHub-only read (#1450).
# shellcheck source=./ci-wait-platform.sh
. "$SCRIPT_DIR/ci-wait-platform.sh"
cw_platform_dispatch "$@"

# --- Arguments -----------------------------------------------------------------
pr=""
level=""
carried_min="0"
ext_used="0"
interval="30"
repo=""
expect_head=""
expect_head_set=0
require_checks="${LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API:-0}"
allow_unverified="${LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED:-0}"
# required_jq: the declared check names as a jq array body of string literals.
required_jq=""
required_n=0
# ignored_gen: the ignored check names as a jq GENERATOR ("a","b"), or `empty`.
# A generator for any(gen; . == $n), which is exact equality. `inside`/`contains`
# would match substrings.
ignored_gen=""
ignored_n=0
# Newline-framed name lists, for the required-and-ignored conflict check.
required_names="
"
ignored_names="
"

# add_required <name> — append one declared check name. gh's --jq has no --arg,
# so the name is spliced into the expression as a "..." literal: a quote or a
# backslash would break out of it, and an empty name is a failed substitution.
add_required() {
    # First, because every check below reads the whole name (#1828).
    [ "${#1}" -le 1000 ] || die_usage "a required check name is over 1000 characters: '$(excerpt "$1")'"
    case "$1" in
        '') die_usage "a required check name is empty" ;;
        *'"'* | *'\'* | *"
"*) die_usage "required check name may not contain a quote, backslash or newline: '$1'" ;;
    esac
    # A control or invisible byte (safe_text would change it) cannot match a
    # real check, and the name is printed later unexcerpted (the fallback's
    # refusal quotes required_jq): refuse it here, once, for flag/env/file (#1404).
    [ "$(safe_text "$1")" = "$1" ] ||
        die_usage "required check name may not contain a control or invisible character: '$(excerpt "$1")'"
    required_jq="$required_jq${required_jq:+,}\"$1\""
    required_n=$((required_n + 1))
    required_names="$required_names$1
"
}

# add_ignored <name> — append one ignored check name; same splice rules.
add_ignored() {
    [ "${#1}" -le 1000 ] || die_usage "an ignored check name is over 1000 characters: '$(excerpt "$1")'"
    case "$1" in
        '') die_usage "an ignored check name is empty" ;;
        *'"'* | *'\'* | *"
"*) die_usage "ignored check name may not contain a quote, backslash or newline: '$1'" ;;
    esac
    [ "$(safe_text "$1")" = "$1" ] ||
        die_usage "ignored check name may not contain a control or invisible character: '$(excerpt "$1")'"
    ignored_gen="$ignored_gen${ignored_gen:+,}\"$1\""
    ignored_n=$((ignored_n + 1))
    ignored_names="$ignored_names$1
"
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --level | --elapsed-min | --extensions-used | --interval | --repo | --expect-head | --require-check | --ignore-check | --platform)
            [ "$#" -ge 2 ] || die_usage "$1 needs a value"
            case "$1" in
                --platform) ;; # resolved by cw_platform_dispatch (gh here)
                --level) level="$2" ;;
                --elapsed-min) carried_min="$2" ;;
                --extensions-used) ext_used="$2" ;;
                --interval) interval="$2" ;;
                --repo) repo="$2" ;;
                --expect-head)
                    expect_head="$2"
                    expect_head_set=1
                    ;;
                --require-check) add_required "$2" ;;
                --ignore-check) add_ignored "$2" ;;
            esac
            shift 2
            ;;
        --require-checks-api)
            require_checks=1
            shift
            ;;
        --allow-unverified-required)
            allow_unverified=1
            shift
            ;;
        --platform=*) # resolved by cw_platform_dispatch (gh here)
            shift
            ;;
        -h | --help)
            command printf '%s\n' "$USAGE"
            exit 0
            ;;
        -*) die_usage "unknown flag '$1'" ;;
        *)
            [ -z "$pr" ] || die_usage "unexpected argument '$1'"
            pr="$1"
            shift
            ;;
    esac
done

[ -n "$pr" ] || die_usage "needs a PR number"
is_nonneg_int "$pr" || die_usage "PR must be a number, got '$pr'"
[ -n "$level" ] || die_usage "needs --level L"
is_nonneg_int "$carried_min" || die_usage "--elapsed-min must be a non-negative integer, got '$carried_min'"
is_nonneg_int "$ext_used" || die_usage "--extensions-used must be a non-negative integer, got '$ext_used'"
is_nonneg_int "$interval" || die_usage "--interval must be a non-negative integer, got '$interval'"
# An explicitly passed but EMPTY value is a failed substitution, not an opt-out:
# reading it as "no flag" would run unpinned — the race this flag exists to stop.
[ "$expect_head_set" = 0 ] || is_sha "$expect_head" ||
    die_usage "--expect-head must be a full 40-char lowercase hex SHA, got '$expect_head'"
if [ -n "${LIBRARIAN_CI_WAIT_REQUIRED_CHECKS:-}" ]; then
    # Split on commas by hand: IFS splitting would drop an empty field (`a,,b`),
    # and an empty name is a usage error, not a no-op.
    rest="$LIBRARIAN_CI_WAIT_REQUIRED_CHECKS,"
    while [ -n "$rest" ]; do
        add_required "${rest%%,*}"
        rest="${rest#*,}"
    done
fi
if [ -n "${LIBRARIAN_CI_WAIT_IGNORED_CHECKS:-}" ]; then
    rest="$LIBRARIAN_CI_WAIT_IGNORED_CHECKS,"
    while [ -n "$rest" ]; do
        add_ignored "${rest%%,*}"
        rest="${rest#*,}"
    done
fi
# A check both required and ignored asks for two contradictory things.
while IFS= read -r name; do
    [ -n "$name" ] || continue
    case "$required_names" in
        *"
$name
"*) die_usage "check '$name' is both required and ignored" ;;
    esac
done <<EOF
$ignored_names
EOF

# --- Repo config: .claude/ci-wait.yml (#1342) ------------------------------------
# A repo declares its aggregate gate ONCE, in a checked-in file this script reads
# itself, so the bare recipe needs no substitution a worktree-isolated session
# could refuse. Read after the flags/env so it can see what the caller ignored.
cli_required_n=$required_n
file_required_n=0
file_allow_unverified=0
config_file=""

# --repo may name another repository; the file describes THIS checkout's.
# Located by cw_locate_config (ci-wait-platform.sh), shared with the GitLab
# dispatch so neither can drop a declaration the other would see (#1450).
[ -n "$repo" ] || cw_locate_config

# yaml_scalar lives in ci-wait-platform.sh, so the GitLab required_checks guard
# reads the key with this same parser (#1471).

# yaml_check_keys FILE — the file holds ONLY the two known keys, unindented,
# each at most once (blank and `#` lines aside). A typo'd, indented, ` :`-spaced
# or BOM-prefixed key would otherwise read as absent: a present declaration
# silently treated as "none" (cycle-3 review, #1342).
yaml_check_keys() {
    local line t key seen=" "
    while IFS= read -r line || [ -n "$line" ]; do
        t="${line#"${line%%[![:space:]]*}"}"
        case "$t" in
            '' | '#'*) continue ;;
        esac
        case "$line" in
            required_checks:*) key=required_checks ;;
            allow_unverified_required:*) key=allow_unverified_required ;;
            [[:space:]]*)
                case "$t" in
                    -*) die_usage ".claude/ci-wait.yml: required_checks needs a comma-separated value on the same line (a YAML list is not read)" ;;
                esac
                die_usage ".claude/ci-wait.yml: indented line '$(excerpt "$line")' — keys are read only at column 0"
                ;;
            *) die_usage ".claude/ci-wait.yml: unrecognised line '$(excerpt "$line")' — the known keys are required_checks and allow_unverified_required, written 'key: value'" ;;
        esac
        case "$seen" in
            *" $key "*) die_usage ".claude/ci-wait.yml: $key is set more than once" ;;
        esac
        seen="$seen$key "
    done <"$1"
}

if [ -n "$config_file" ]; then
    yaml_check_keys "$config_file"
    if v="$(yaml_scalar allow_unverified_required "$config_file")"; then
        case "$v" in
            true) file_allow_unverified=1 ;;
            false) ;;
            *) die_usage ".claude/ci-wait.yml: allow_unverified_required must be true or false, got '$(excerpt "$v")'" ;;
        esac
    fi
    if v="$(yaml_scalar required_checks "$config_file")"; then
        [ -n "$v" ] ||
            die_usage ".claude/ci-wait.yml: required_checks needs a comma-separated value on the same line (a YAML list is not read)"
        rest="$v,"
        while [ -n "$rest" ]; do
            name="${rest%%,*}"
            rest="${rest#*,}"
            name="${name#"${name%%[![:space:]]*}"}"
            name="${name%"${name##*[![:space:]]}"}"
            [ -n "$name" ] ||
                die_usage ".claude/ci-wait.yml: required_checks has an empty name in '$(excerpt "$v")'"
            case "$name" in
                *\"* | *\'*) die_usage ".claude/ci-wait.yml: required_checks has an unbalanced or stray quote in '$(excerpt "$v")' — quote the whole value, not each name" ;;
            esac
            case "$ignored_names" in
                *"
$name
"*)
                    # The caller excused it (a tiered review wait, #1329): the
                    # full run, not this wait, proves that gate. Flag/env names
                    # in the same conflict stay a usage error above.
                    command printf "ci-wait: .claude/ci-wait.yml requires '%s', but this wait ignores it — not required here\n" "$(excerpt "$name")" >&2
                    continue
                    ;;
            esac
            case "$required_names" in
                *"
$name
"*) continue ;;
            esac
            add_required "$name"
            file_required_n=$((file_required_n + 1))
            command printf "ci-wait: .claude/ci-wait.yml requires: %s\n" "$(excerpt "$name")" >&2
        done
    fi
fi
[ -n "$ignored_gen" ] || ignored_gen="empty"
# Validate each env value itself, not $require_checks / $allow_unverified: the
# twin flag overwrites those with 1, which would let a malformed env value pass
# unreported (#1391, #1393).
case "${LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API:-0}" in
    0 | 1) ;;
    *) die_usage "LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API must be 0 or 1, got '$(excerpt "$LIBRARIAN_CI_WAIT_REQUIRE_CHECKS_API")'" ;;
esac
case "${LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED:-0}" in
    0 | 1) ;;
    *) die_usage "LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED must be 0 or 1, got '$(excerpt "$LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED")'" ;;
esac
is_nonneg_int "$POLL_TIMEOUT_SECS" && [ "$POLL_TIMEOUT_SECS" -ge 1 ] ||
    die_usage "LIBRARIAN_CI_WAIT_POLL_TIMEOUT must be an integer >= 1, got '$POLL_TIMEOUT_SECS'"
bounded_run_available || {
    command printf 'ci-wait: cannot bound gh calls on this host (bounded_run unavailable)\n' >&2
    exit 3
}
# --level is validated by ci-wait-timeout.sh, the one owner of that rule; its
# exit 2 surfaces below as ours on the first poll.

# --- One poll --------------------------------------------------------------------
# Reduce every check to one word with gh's own --jq, so no jq binary is needed.
# Order matters: a failure wins over pending (a red check is final regardless of
# what is still running), and the empty list is pending, never pass.
# A declared required check (#1338) that is not listed at all is pending: the
# failure rule still comes first, so a red listed check stays final.
JQ_REDUCE='map(select(.name as $n | any('"$ignored_gen"'; . == $n) | not))
  | . as $all | map(.bucket) | if length == 0 then "pending"
  elif any(.[]; . == "fail" or . == "cancel") then "fail"
  elif any(.[]; . == "pending") then "pending"
  elif ['"$required_jq"'] - ($all | map(.name)) | length > 0 then "pending"
  else "pass" end'

# Actions-runs reduction for the fallback. First keep only the LATEST run per
# workflow (by createdAt): one SHA routinely carries several runs of the same
# workflow — a push + pull_request double trigger, or a re-dispatch after a
# cancel — and an older red run beside a newer green one must not fail the PR.
# "Same workflow" is name AND workflowDatabaseId: two workflow FILES may share a
# `name:`, and keying on the name alone would let one file's newer green run
# hide the other file's red one.
# Then the same precedence as JQ_REDUCE: a red run is final, anything
# unfinished is pending, and ZERO runs is pending — a head commit whose
# workflows have not started yet must never read as green. Green is an
# ALLOWLIST (success/skipped/neutral): a conclusion this file does not know
# (`stale`, or one GitHub adds later) waits rather than passes.
#
# The read is ONE page of RUNS_LIMIT runs. A full page may be truncated, and a
# workflow whose latest run failed could then sit past it — the reduction would
# never see the failure and read green. So a full page is the word `truncated`,
# which fails loud: an incomplete read must never look like a complete one.
RUNS_LIMIT=1000
JQ_RUNS='if length >= '"$RUNS_LIMIT"' then "truncated" else
  group_by([.workflowName, .workflowDatabaseId]) | map(max_by(.createdAt))
  | if length == 0 then "pending"
  elif any(.[]; .conclusion == "failure" or .conclusion == "cancelled"
    or .conclusion == "timed_out" or .conclusion == "action_required"
    or .conclusion == "startup_failure") then "fail"
  elif any(.[]; .status != "completed" or (.conclusion != "success"
    and .conclusion != "skipped" and .conclusion != "neutral")) then "pending"
  else "pass" end end'

# Tiered CI in the Actions fallback (#1329): the latest run per workflow that
# FAILED, one id per line, so its jobs can be read. And the excusal read of one
# such run: `excused` only when it has a failing job and every failing job is
# ignored. A run that failed with no failing job stays a failure.
JQ_RUNS_FAILED='group_by([.workflowName, .workflowDatabaseId]) | map(max_by(.createdAt))
  | .[] | select(.conclusion == "failure") | .databaseId'
JQ_JOBS_EXCUSED='[.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled"
    or .conclusion == "timed_out" or .conclusion == "action_required"
    or .conclusion == "startup_failure") | .name] as $bad
  | if ($bad | length) > 0 and all($bad[]; . as $n | any('"$ignored_gen"'; . == $n))
    then "excused" else "failed" end'

# Cross-check for a checks-mode pass (#1338): `active` when the latest run of
# any workflow on the head is unfinished (a rerun re-queues its run), else
# `idle` — including zero runs, which says nothing about external CI. A full
# page is `truncated`, for the same reason as JQ_RUNS.
JQ_RUNS_ACTIVE='if length >= '"$RUNS_LIMIT"' then "truncated" else
  group_by([.workflowName, .workflowDatabaseId]) | map(max_by(.createdAt))
  | if any(.[]; .status != "completed") then "active" else "idle" end end'

# The exact refusal gh relays when a fine-grained PAT reads the checks API. The
# fallback keys on THIS phrase only — a bare "403" also matches a rate limit,
# which the Actions API would hit just the same.
PAT_REFUSAL="Resource not accessible by personal access token"

# --repo forwarded to every gh call. The `+` expansion keeps an empty array safe
# under `set -u` on bash 3.2.
repo_args=()
[ -z "$repo" ] || repo_args=(--repo "$repo")

# gh_bounded <gh args>… — run one bounded gh call. Sets GH_OUT to gh's STDOUT
# (the answer every caller parses) and GH_ERR to its STDERR (diagnostics), and
# returns gh's exit code (124 = no answer in time). Call it bare, never inside
# `$( )`: the two globals are how stderr survives the call.
#
# bounded_run keeps the streams apart (its note 4, since #1424): it relays the
# subject's stdout to stdout and its stderr to stderr. So `$( )` already
# captures stdout alone, and gh >= 2.106's multi-line stderr `hint:` blocks can
# no longer break a parse here (#1418; the PR #1293 incident). What `$( )`
# cannot do is capture stderr, and callers need it: the PAT refusal is matched
# on it, and gh_diag quotes it. Relayed, it would only reach the terminal. gh's
# stderr goes to a file in a private temp dir instead, removed before return on
# every path — bounded_run always returns, including on a 124. (A signal that
# kills this script mid-call is the one path not covered: no trap, the same as
# bounded_run's own marker dir. The dir is mktemp's 0700.)
#
# _gh_split EXECs gh, so the pid bounded_run signals on a timeout IS gh, not a
# subshell that would leave gh running after the kill. Its `2>` redirect is
# also the proof gh was started: the stderr file exists only once _gh_split ran.
GH_OUT=""
GH_ERR=""
_gh_split() {
    local f="$1"
    shift
    exec gh "$@" 2>"$f"
}
# gh_not_run <why> — gh was never started, so say so here rather than let a
# caller's "gh … failed (exit N): <gh stderr>" line credit gh with a failure it
# never had. `exit 3`, not a return: every call sits in a poll's `$( )`, so it
# ends that poll and the run exits 3 — the same code it would reach called
# directly.
gh_not_run() {
    command printf 'ci-wait: %s (TMPDIR=%s) — gh was not run\n' "$1" "${TMPDIR:-/tmp}" >&2
    exit 3
}
gh_bounded() {
    local errd rc=0
    GH_OUT=""
    GH_ERR=""
    errd="$(command mktemp -d 2>/dev/null)" ||
        gh_not_run "cannot create a temp dir for gh's stderr"
    GH_OUT="$(bounded_run "$POLL_TIMEOUT_SECS" _gh_split "$errd/err" "$@")" || rc=$?
    # No stderr file means _gh_split never reached its redirect. On a 124 that
    # is the watcher firing first (a loaded host): still a timeout, so fall
    # through and let the caller report "did not answer". Any other rc means gh
    # was never started — bounded_run refused (its own `mktemp -d` failed,
    # returned 2) or the redirect itself failed — and that rc is not gh's.
    # tests/ci-wait/30-head-pinning.sh pins both arms by slicing this function.
    if [ ! -e "$errd/err" ] && [ "$rc" -ne 124 ]; then
        command rm -rf "$errd"
        gh_not_run "gh could not be started (exit $rc)"
    fi
    GH_ERR="$(command cat "$errd/err" 2>/dev/null)" || :
    command rm -rf "$errd"
    return "$rc"
}

# gh_diag — what an error message quotes: gh's stdout, then its stderr, so a
# failure names gh's own diagnostic whichever stream carried it.
gh_diag() {
    command printf '%s%s' "$GH_OUT" "${GH_ERR:+${GH_OUT:+; }gh stderr: $GH_ERR}"
}

# stderr_line_starts <prefix> — true when a line of GH_ERR begins with prefix.
# Per line, not a substring: a hint block may sit beside the diagnostic, and a
# different error that merely CONTAINS the phrase must not match.
stderr_line_starts() {
    local line
    while IFS= read -r line; do
        case "$line" in "$1"*) return 0 ;; esac
    done <<EOF
$GH_ERR
EOF
    return 1
}

# resolve_head — print the PR's current head SHA (gh pr view headRefOid). Any
# failure, or an answer that is not a full SHA, is exit 3: an unpinned verdict
# must never stand in for a pinned one.
resolve_head() {
    local rc=0
    gh_bounded pr view "$pr" ${repo_args[@]+"${repo_args[@]}"} \
        --json headRefOid --jq .headRefOid || rc=$?
    if [ "$rc" -eq 124 ]; then
        command printf 'ci-wait: gh pr view %s did not answer within %ss\n' "$pr" "$POLL_TIMEOUT_SECS" >&2
        return 3
    elif [ "$rc" -ne 0 ]; then
        command printf 'ci-wait: gh pr view %s failed (exit %s): %s\n' "$pr" "$rc" "$(gh_diag)" >&2
        return 3
    fi
    # stdout alone is the answer, so it must BE one full SHA. #1271's pick-the-
    # SHA-line workaround is gone with its cause (a stderr hint merged into the
    # capture, #1418): anything else on stdout now fails closed.
    is_sha "$GH_OUT" || {
        command printf 'ci-wait: gh pr view %s returned no usable head SHA: %s\n' "$pr" "$(gh_diag)" >&2
        return 3
    }
    command printf '%s' "$GH_OUT"
}

# poll_checks — one read of the checks API, pinned to the PR head. Prints
# `checks <word> <sha>`, or the bare token `pat-refused` when the token cannot
# read checks at all. The checks read sits between two head reads: if the head
# moved in between, the state may be either commit's, so it is pending.
poll_checks() {
    local before after word
    before="$(resolve_head)" || return 3
    word="$(read_checks)" || return 3
    if [ "$word" = pat-refused ]; then
        command printf 'pat-refused'
        return 0
    fi
    after="$(resolve_head)" || return 3
    [ "$before" = "$after" ] || word="pending"
    if [ "$word" = pass ]; then
        runs_active "$after" || return 3
        [ "$RUNS_WORD" = idle ] || word="pending"
    fi
    command printf 'checks %s %s' "$word" "$after"
}

# runs_active <sha> — set RUNS_WORD to active | idle for the head's Actions
# runs. Returns 3 on any read failure: a cross-check that could not run must
# never confirm a pass.
RUNS_WORD=""
runs_active() {
    local rc=0 out
    gh_bounded run list --commit "$1" ${repo_args[@]+"${repo_args[@]}"} \
        --limit "$RUNS_LIMIT" --json workflowName,workflowDatabaseId,createdAt,status --jq "$JQ_RUNS_ACTIVE" || rc=$?
    out="$GH_OUT"
    if [ "$rc" -eq 124 ]; then
        command printf 'ci-wait: gh run list --commit %s (rerun cross-check) did not answer within %ss\n' "$1" "$POLL_TIMEOUT_SECS" >&2
        return 3
    elif [ "$rc" -ne 0 ]; then
        command printf 'ci-wait: gh run list --commit %s (rerun cross-check) failed (exit %s): %s\n' "$1" "$rc" "$(gh_diag)" >&2
        return 3
    fi
    case "$out" in
        active | idle) RUNS_WORD="$out" ;;
        truncated)
            command printf 'ci-wait: %s has %s+ Actions runs — the read may be truncated, so it cannot be judged; check CI by hand\n' "$1" "$RUNS_LIMIT" >&2
            return 3
            ;;
        *)
            command printf 'ci-wait: unreadable Actions run state from gh (rerun cross-check): %s\n' "$(gh_diag)" >&2
            return 3
            ;;
    esac
}

# read_checks — the bare checks-API word: pass | fail | pending | pat-refused.
read_checks() {
    local rc=0 out
    gh_bounded pr checks "$pr" ${repo_args[@]+"${repo_args[@]}"} \
        --json bucket,name --jq "$JQ_REDUCE" || rc=$?
    out="$GH_OUT"
    # gh signals the check state in its exit code too (8 = pending, 1 = a check
    # failed), so 0/1/8 are all readable answers — provided STDOUT is one of the
    # three words below. A real gh error also exits 1, but then stdout is empty
    # or not a word, so the word check rejects it and the stderr arms below
    # classify the diagnostic: the WORD is authoritative.
    case "$rc" in
        0 | 1 | 8) ;;
        124)
            command printf 'ci-wait: gh pr checks %s did not answer within %ss\n' "$pr" "$POLL_TIMEOUT_SECS" >&2
            return 3
            ;;
        *)
            command printf 'ci-wait: gh pr checks %s failed (exit %s): %s\n' "$pr" "$rc" "$(gh_diag)" >&2
            return 3
            ;;
    esac
    # The answer word is read from STDOUT only (#1418): a gh `hint:` block on
    # stderr must not turn a readable state into exit 3.
    case "$out" in
        pass | fail | pending)
            command printf '%s' "$out"
            return 0
            ;;
    esac
    # The two arms below read STDERR on purpose — gh prints these diagnostics
    # there, not on stdout. Dropping stderr would make both stop firing silently.
    #
    # A PR whose workflows have not registered yet makes gh exit 1 with this
    # diagnostic instead of printing `[]`. It is the same race the empty-list
    # rule covers, so it is pending, never a hard failure on poll 1. Anchored to
    # the START of a stderr line, so a different error that merely contains the
    # phrase still fails loud.
    if stderr_line_starts "no checks reported on the "; then
        [ "$rc" -eq 1 ] && command printf 'pending' && return 0
        command printf 'ci-wait: unexpected gh output (exit %s): %s\n' "$rc" "$(gh_diag)" >&2
        return 3
    fi
    case "$GH_ERR" in
        *"$PAT_REFUSAL"*)
            if [ "$rc" -eq 1 ] && [ "$require_checks" = 0 ]; then
                command printf 'pat-refused'
                return 0
            fi
            command printf 'ci-wait: the checks API refused this token (a fine-grained PAT cannot hold checks=read)%s: %s\n' \
                "$([ "$require_checks" = 1 ] && command printf ', and --require-checks-api forbids the Actions fallback')" \
                "$(gh_diag)" >&2
            return 3
            ;;
    esac
    command printf 'ci-wait: unreadable check state from gh: %s\n' "$(gh_diag)" >&2
    return 3
}

# poll_actions — one read of the Actions runs for the PR's CURRENT head. Prints
# `actions <word> <sha>`. The SHA is resolved afresh on every call, never
# cached: a push mid-wait moves the head, and the old commit's runs say nothing
# about the new one.
poll_actions() {
    local rc=0 sha out excused=""
    sha="$(resolve_head)" || return 3
    if [ "$ignored_n" -gt 0 ]; then
        excused="$(excused_runs "$sha")" || return 3
    fi
    # An excused run reads as success, keyed on its id AND its failure: a rerun
    # in the meantime resets the conclusion and is judged afresh.
    gh_bounded run list --commit "$sha" ${repo_args[@]+"${repo_args[@]}"} \
        --limit "$RUNS_LIMIT" --json workflowName,workflowDatabaseId,databaseId,createdAt,status,conclusion \
        --jq "map(if (.databaseId as \$i | any(${excused:-empty}; . == \$i)) and .conclusion == \"failure\"
            then .conclusion = \"success\" else . end) | $JQ_RUNS" || rc=$?
    out="$GH_OUT"
    if [ "$rc" -eq 124 ]; then
        command printf 'ci-wait: gh run list --commit %s did not answer within %ss\n' "$sha" "$POLL_TIMEOUT_SECS" >&2
        return 3
    elif [ "$rc" -ne 0 ]; then
        command printf 'ci-wait: gh run list --commit %s failed (exit %s): %s\n' "$sha" "$rc" "$(gh_diag)" >&2
        return 3
    fi
    case "$out" in
        pass | fail | pending) command printf 'actions %s %s' "$out" "$sha" ;;
        truncated)
            command printf 'ci-wait: %s has %s+ Actions runs — the read may be truncated, so it cannot be judged; check CI by hand\n' "$sha" "$RUNS_LIMIT" >&2
            return 3
            ;;
        *)
            command printf 'ci-wait: unreadable Actions run state from gh: %s\n' "$(gh_diag)" >&2
            return 3
            ;;
    esac
}

# excused_runs <sha> — print the failed latest-per-workflow run ids whose every
# failing job is ignored, as a jq generator body ("1,2"), or nothing. Returns 3
# on any read failure: an excusal that could not be read excuses nothing.
excused_runs() {
    local rc=0 ids id word list=""
    gh_bounded run list --commit "$1" ${repo_args[@]+"${repo_args[@]}"} \
        --limit "$RUNS_LIMIT" --json workflowName,workflowDatabaseId,databaseId,createdAt,conclusion \
        --jq "$JQ_RUNS_FAILED" || rc=$?
    ids="$GH_OUT"
    if [ "$rc" -ne 0 ]; then
        command printf 'ci-wait: gh run list --commit %s (ignored-check excusal) failed (exit %s): %s\n' "$1" "$rc" "$(gh_diag)" >&2
        return 3
    fi
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        is_nonneg_int "$id" || {
            command printf 'ci-wait: unreadable run id from gh (ignored-check excusal): %s\n' "$id" >&2
            return 3
        }
        rc=0
        gh_bounded run view "$id" ${repo_args[@]+"${repo_args[@]}"} --json jobs --jq "$JQ_JOBS_EXCUSED" || rc=$?
        word="$GH_OUT"
        if [ "$rc" -ne 0 ]; then
            command printf 'ci-wait: gh run view %s (ignored-check excusal) failed (exit %s): %s\n' "$id" "$rc" "$(gh_diag)" >&2
            return 3
        fi
        case "$word" in
            excused) list="$list${list:+,}$id" ;;
            failed) ;;
            *)
                command printf 'ci-wait: unreadable job state for run %s: %s\n' "$id" "$(gh_diag)" >&2
                return 3
                ;;
        esac
    done <<EOF
$ids
EOF
    command printf '%s' "$list"
}

# val <key> <text> — the value of a `key=value` line. Pure bash: no sed/grep.
val() {
    local line
    while IFS= read -r line; do
        case "$line" in
            "$1="*)
                command printf '%s' "${line#"$1"=}"
                return 0
                ;;
        esac
    done <<EOF
$2
EOF
    return 1
}

emit() {
    # required_verified (#1347): `-` with nothing declared, else 1 only when the
    # checks API — the one source that sees check names — decided the result.
    local rv="-"
    if [ "$required_n" -gt 0 ]; then
        rv=0
        [ "$source" = checks ] && rv=1
    fi
    command printf 'result=%s\nverdict=%s\nelapsed_min=%s\nextensions_used=%s\nceiling_min=%s\nsource=%s\nhead=%s\nrequired_verified=%s\n' \
        "$1" "$verdict" "$elapsed" "$ext_used" "$ceiling" "$source" "$head" "$rv"
}

# --- Loop -----------------------------------------------------------------------
# Without --expect-head the verdict is pinned only to whatever GitHub calls the
# PR head, which lags a push. Say so once, on stderr: exit codes are unchanged.
[ -n "$expect_head" ] || command printf '%s\n' "ci-wait: warning: no --expect-head, so this result is not pinned to a pushed SHA — a just-pushed head can read the previous commit's green checks (#1271)" >&2

start="$(command date +%s)"
verdict="-"
elapsed="$carried_min"
ceiling="-"
source="checks"
head="-"
head_noted=0

while :; do
    if [ "$source" = checks ]; then
        polled="$(poll_checks)" || exit 3
        if [ "$polled" = pat-refused ]; then
            source="actions"
            command printf '%s\n' "ci-wait: checks API refused this token (fine-grained PAT: checks=read is App-only); falling back to GitHub Actions runs on the PR head — commit statuses and third-party app checks are NOT covered (--require-checks-api disables this)" >&2
            # The file's allow_unverified_required covers only its OWN
            # declarations (#1342); a flag/env name needs the flag/env opt-in.
            if [ "$allow_unverified" = 0 ] && { [ "$cli_required_n" -gt 0 ] ||
                { [ "$file_required_n" -gt 0 ] && [ "$file_allow_unverified" = 0 ]; }; }; then
                # Fail closed (#1347): a declared gate that cannot be seen must
                # not read as passed. Exit 3 is "never a green" to every caller.
                command printf 'ci-wait: the Actions fallback cannot see job names, so the %s required check(s) (%s) cannot be verified — refusing rather than judging by workflow runs; pass --allow-unverified-required (or LIBRARIAN_CI_WAIT_ALLOW_UNVERIFIED_REQUIRED=1) to accept an unverified result, which then prints required_verified=0\n' \
                    "$required_n" "$required_jq" >&2
                # File-only declarations have a repo-level opt-in too; say so.
                [ "$cli_required_n" -gt 0 ] ||
                    command printf 'ci-wait: every declaration here comes from .claude/ci-wait.yml — its allow_unverified_required: true opts in for its own names\n' >&2
                exit 3
            fi
            # Name the opt-in that actually applied, so a required_verified=0
            # is traced to the flag/env or to the checked-in file.
            opt_in_by="--allow-unverified-required"
            [ "$allow_unverified" = 1 ] ||
                opt_in_by=".claude/ci-wait.yml allow_unverified_required: true"
            [ "$required_n" -eq 0 ] ||
                command printf 'ci-wait: the Actions fallback cannot see job names, so the %s required check(s) cannot be verified — judging by workflow runs only (%s); the result carries required_verified=0\n' "$required_n" "$opt_in_by" >&2
        fi
    fi
    if [ "$source" = actions ]; then
        polled="$(poll_actions)" || exit 3
    fi
    # `<source> <word> <sha>` — the word is the second field, the SHA the third.
    state="${polled#* }"
    head="${state#* }"
    state="${state%% *}"
    # The PR has not caught up to the caller's push: whatever its checks say,
    # they are about another commit.
    if [ -n "$expect_head" ] && [ "$head" != "$expect_head" ]; then
        state="pending"
        [ "$head_noted" = 1 ] || command printf 'ci-wait: PR head is %s, not the expected %s — waiting for it to catch up\n' "$head" "$expect_head" >&2
        head_noted=1
    fi
    now="$(command date +%s)"
    elapsed=$((carried_min + (now - start) / 60))

    case "$state" in
        pass)
            emit pass
            exit 0
            ;;
        fail)
            emit fail
            exit 1
            ;;
    esac

    # Still pending: can it end at all? Skipped while the PR head is not the
    # expected one, whose mergeability is not known yet.
    if [ -z "$expect_head" ] || [ "$head" = "$expect_head" ]; then
        if pr_conflict_poll ci-wait "$POLL_TIMEOUT_SECS" "$pr" "$head" ${repo_args[@]+"${repo_args[@]}"}; then
            emit conflict
            exit "$PR_CONFLICT_EXIT"
        fi
    fi

    # Still pending: ask the one owner of the bound what to do.
    hrc=0
    decision="$("$TIMEOUT_HELPER" check --elapsed-min "$elapsed" \
        --level "$level" --extensions-used "$ext_used" 2>&1)" || hrc=$?
    if [ "$hrc" -ne 0 ]; then
        command printf 'ci-wait: ci-wait-timeout.sh refused (exit %s):\n%s\n' "$hrc" "$decision" >&2
        # A usage error there is a usage error here (bad --level, bad env).
        [ "$hrc" -eq 2 ] && exit 2
        exit 3
    fi
    verdict="$(val verdict "$decision" || true)"
    ceiling="$(val ceiling_min "$decision" || true)"
    new_ext="$(val extensions_used "$decision" || true)"

    case "$verdict" in
        checkpoint | stop)
            if pr_conflict_confirm "$interval" ci-wait "$POLL_TIMEOUT_SECS" "$pr" "$head" ${repo_args[@]+"${repo_args[@]}"}; then
                emit conflict
                exit "$PR_CONFLICT_EXIT"
            fi
            ;;
    esac
    case "$verdict" in
        continue) ;;
        extend)
            # Never carry an unparsed value forward: an empty K would make the
            # next helper call a usage error mid-wait.
            is_nonneg_int "$new_ext" || {
                command printf 'ci-wait: extend without a numeric extensions_used: %s\n' "$decision" >&2
                exit 3
            }
            ext_used="$new_ext"
            ;;
        checkpoint)
            emit pending
            exit 8
            ;;
        stop)
            emit pending
            exit 9
            ;;
        *)
            command printf 'ci-wait: unknown verdict from ci-wait-timeout.sh: %s\n' "$decision" >&2
            exit 3
            ;;
    esac

    command sleep "$interval"
done
