#!/usr/bin/env bash
# Ephemeral-port allocation + retry helper — tests/lib/free-port.sh (issue #780).
#
# WHAT THIS GATE EXISTS TO PROVE. A suite allocates a port by binding
# `127.0.0.1:0`, reading it back, and closing, then starts a server on the NUMBER.
# The window between close and real bind is a TOCTOU another process can win.
# #780's fix is a shared allocate-and-retry helper — and its AC4 says to exercise
# the recovery DELIBERATELY, "rather than trusting a race that does not
# reproduce". The race has been observed zero times in CI, so a test that merely
# calls the helper and watches it succeed would prove nothing: it would pass
# identically against a one-shot allocator.
#
# So the fixture manufactures the lost race instead of waiting for one. A real
# socket SQUATS a real port and holds it for the duration; the allocator is
# shadowed to hand that squatted port out FIRST; and the callback performs a
# GENUINE bind of whatever port it is handed. Attempt 1 therefore fails the way a
# lost race fails — on an occupied port, at bind time, not at allocation time.
#
# THE TEETH ARE THE DIVERGENCE ARM. `attempts=2` recovering is only evidence when
# `attempts=1` against the IDENTICAL fixture fails. Without that arm the recovery
# case is a tautology that passes with and without the retry — the failure mode
# this repo has hit repeatedly (fixture-must-express-the-divergent-case). The two
# arms differ in exactly one input: the attempt count.
#
# Runtime: python3 (any version — only `socket` is used, so the 3.11 floor the
# shipped tools carry does not apply). Skips cleanly when it is absent.
# bash-3.2 + BSD grep/sed clean; `command`-prefixed coreutils per convention.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=tests/lib/free-port.sh
source "$SCRIPT_DIR/lib/free-port.sh"

test_suite "free-port allocation + retry (#780)"

python_missing() { ! command -v python3 >/dev/null 2>&1; }

# Keep the REAL allocator under a second name so a shadowed free_port can still
# delegate to it — and so restoring after a fixture needs no second copy of the
# allocation idiom (which test_no_second_copy_of_the_idiom below would flag, in
# this very file). `declare -f` prints the definition; dropping its first line
# leaves the body to re-attach under the new name. bash-3.2 supports both.
eval "real_free_port() $(declare -f free_port | command sed '1d')"

# restore_alloc — put the plain delegating allocator back after a fixture.
restore_alloc() { eval 'free_port() { real_free_port; }'; }
restore_alloc

SQUATTED=""

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
SQUAT_PID=""
cleanup() {
    [ -n "$SQUAT_PID" ] && command kill "$SQUAT_PID" 2>/dev/null || true
    command rm -rf "$WORKDIR"
}
trap cleanup EXIT

# --- Fixture: a genuinely occupied port -------------------------------------

# squat_one <port> — ONE squat attempt: bind <port> and HOLD it in a live
# process. Returns 0 once the port is confirmed held.
#
# It must keep the socket OPEN (that is the whole point — an allocate-and-close
# would leave the port free and the fixture would prove nothing), and it must
# listen(), so a competing bind fails rather than being absorbed by SO_REUSEADDR
# on some platforms.
#
# The port is passed IN rather than read back from a bind-0 — deliberately, so
# this file never contains the allocation idiom that
# test_no_second_copy_of_the_idiom greps for. A fixture carrying the very pattern
# the gate bans would make that gate unable to tell a real copy from itself.
squat_one() {
    command python3 "$WORKDIR/squat.py" "$1" "$WORKDIR/squatted" >/dev/null 2>&1 &
    SQUAT_PID=$!

    local waited=0
    while [ ! -s "$WORKDIR/squatted" ]; do
        # The squatter died — that port was taken from under us. Fail this
        # attempt so with_free_port hands us a fresh one.
        command kill -0 "$SQUAT_PID" 2>/dev/null || {
            wait "$SQUAT_PID" 2>/dev/null || true
            SQUAT_PID=""
            return 1
        }
        command sleep 0.1
        waited=$((waited + 1))
        if [ "$waited" -gt 50 ]; then
            command kill "$SQUAT_PID" 2>/dev/null || true
            SQUAT_PID=""
            return 1
        fi
    done
    return 0
}

# squat_port — hold a real port for the duration of a test, setting SQUATTED.
#
# It squats THROUGH with_free_port, which is a nice property rather than a
# circularity: the helper is already proven to hand out a bindable port by
# test_free_port_allocates_a_bindable_port, and letting it retry here means the
# fixture itself cannot flake on the very race it exists to simulate.
squat_port() {
    command rm -f "$WORKDIR/squatted"
    command cat >"$WORKDIR/squat.py" <<'PY'
import socket, sys, time
s = socket.socket()
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(1)
with open(sys.argv[2], "w") as fh:
    fh.write(sys.argv[1])
time.sleep(300)
PY
    with_free_port 3 squat_one || return 1
    SQUATTED="$FREE_PORT"
}

# try_bind <port> — the callback under test. A GENUINE bind: succeeds on a free
# port, fails on the squatted one. This is what makes the fixture a real
# contention test rather than a mocked return code.
try_bind() {
    command python3 - "$1" >/dev/null 2>&1 <<'PY'
import socket, sys
s = socket.socket()
s.bind(("127.0.0.1", int(sys.argv[1])))
s.close()
PY
}

# try_bind_logged <logfile> <port> — same, recording each port it was handed so a
# test can assert the SECOND attempt used a DIFFERENT port (a retry that re-tried
# the same number would recover from nothing).
try_bind_logged() {
    command printf '%s\n' "$2" >>"$1"
    try_bind "$2"
}

# shadow_alloc_squatted_then_real — replace free_port so its FIRST call returns
# the squatted port and every later call delegates to the real allocator.
#
# This is the seam with_free_port was written for: it calls `free_port` by NAME
# rather than inlining the python, precisely so a fixture can inject contention
# without a test-only branch inside the code under test.
#
# THE CALL COUNT IS KEPT IN A FILE, not a variable. with_free_port invokes the
# allocator as `port="$(free_port)"` — a command substitution, i.e. a SUBSHELL —
# so a shell-variable increment is discarded when it exits and the shadow would
# hand out the squatted port on every attempt, never advancing. Observed exactly
# that: the counter read 0 after two real calls, and the retry "failed to
# recover" from a fixture that was in fact re-serving the occupied port forever.
shadow_alloc_squatted_then_real() {
    command printf '0\n' >"$WORKDIR/alloc-calls"
    eval 'free_port() {
        local n
        n=$(( $(command cat "$WORKDIR/alloc-calls") + 1 ))
        command printf "%s\n" "$n" >"$WORKDIR/alloc-calls"
        if [ "$n" -eq 1 ]; then
            command printf "%s\n" "$SQUATTED"
            return 0
        fi
        real_free_port
    }'
}

# alloc_calls — how many times the shadowed allocator was invoked.
alloc_calls() { command cat "$WORKDIR/alloc-calls" 2>/dev/null || command printf '0\n'; }

# --- Tests ------------------------------------------------------------------

# The helper alone: a port it hands out is real and bindable.
test_free_port_allocates_a_bindable_port() {
    if python_missing; then
        skip_test "python3 not available"
        return 0
    fi
    local p
    p="$(real_free_port)" || {
        _fail "real_free_port returned non-zero"
        return 1
    }
    assert_not_empty "$p" "free_port emits a port"
    assert_true "[ \"$p\" -gt 0 ] && [ \"$p\" -lt 65536 ]" \
        "free_port emits a plausible TCP port"
    assert_true "try_bind $p" "The emitted port is actually bindable"
}

# The fail-loud branch, driven by FORCING the runtime absent rather than by
# skipping when it happens to be (the self-skipping-test-hides-the-risky-branch
# class: a skip-if-absent guard only ever covers the present arm, and this repo's
# CI always has python3, so that branch would never run anywhere).
#
# An empty PATH is what makes `command python3` unresolvable. The assertion that
# matters is the RETURN CODE: a silent empty echo here is the failure mode the
# fail-loud posture exists to prevent — a caller would start a server on "" and
# report a confusing downstream error instead of the real cause.
test_missing_runtime_fails_loud() {
    local out rc
    out="$(PATH="$WORKDIR/empty-path" free_port 2>"$WORKDIR/noruntime.err")"
    rc=$?
    assert_true "[ $rc -ne 0 ]" "free_port returns NON-ZERO when no python3 resolves"
    assert_equals "" "$out" "It emits no port on stdout"
    assert_file_contains "$WORKDIR/noruntime.err" "could not allocate" \
        "It says why on stderr rather than failing mutely"
}

# AC4 — the recovery. Attempt 1 hits a genuinely occupied port and fails at BIND
# time; the retry re-allocates and succeeds.
test_retry_recovers_from_an_occupied_port() {
    if python_missing; then
        skip_test "python3 not available"
        return 0
    fi
    squat_port || {
        _fail "could not squat a port"
        return 1
    }
    shadow_alloc_squatted_then_real

    local log="$WORKDIR/attempts-2.log"
    : >"$log"
    if with_free_port 2 try_bind_logged "$log"; then
        assert_equals "2" "$(alloc_calls)" \
            "A lost race costs exactly one extra allocation"
        assert_true "[ -n \"$FREE_PORT\" ]" "FREE_PORT is set to the winning port"
        assert_true "[ \"$FREE_PORT\" != \"$SQUATTED\" ]" \
            "The winning port is NOT the squatted one"
        assert_equals "2" "$(command wc -l <"$log" | command tr -d ' ')" \
            "The callback ran twice — the retry re-attempts the START, not just the allocation"
        assert_equals "$SQUATTED" "$(command sed -n '1p' "$log")" \
            "Attempt 1 was handed the occupied port"
    else
        _fail "with_free_port 2 did not recover from an occupied port"
    fi
    restore_alloc
}

# THE TEETH. Same fixture, same squatted port, attempts=1 — must FAIL. Without
# this arm the case above passes whether or not the retry exists.
test_single_attempt_fails_on_the_same_fixture() {
    if python_missing; then
        skip_test "python3 not available"
        return 0
    fi
    squat_port || {
        _fail "could not squat a port"
        return 1
    }
    shadow_alloc_squatted_then_real

    if with_free_port 1 try_bind; then
        _fail "with_free_port 1 SUCCEEDED against an occupied port" \
            "the fixture is not producing real contention — the recovery test above proves nothing"
    else
        assert_equals "1" "$(alloc_calls)" "attempts=1 allocates exactly once"
        assert_equals "" "$FREE_PORT" \
            "An exhausted retry leaves FREE_PORT EMPTY — a caller cannot mistake it for a usable port"
    fi
    restore_alloc
}

# The port is appended LAST, after the caller's leading args. That contract is
# what lets the real call site pass its existing `<sandbox> <port>` starter
# with no wrapper closure.
test_port_is_appended_after_leading_args() {
    if python_missing; then
        skip_test "python3 not available"
        return 0
    fi
    local out="$WORKDIR/args.txt"
    record_args() {
        command printf '%s\n' "$*" >"$out"
        return 0
    }
    with_free_port 2 record_args alpha beta || {
        _fail "with_free_port failed on a trivially-succeeding callback"
        return 1
    }
    assert_equals "alpha beta $FREE_PORT" "$(command cat "$out")" \
        "Callback receives its leading args first and the port LAST"
    unset -f record_args
}

# A bad attempt count is a caller bug, not a lost race — it must not silently
# behave like attempts=1.
test_zero_attempts_is_rejected() {
    # FREE_PORT is seeded with a sentinel and with_free_port is called IN THIS
    # SHELL, redirecting stderr to a file rather than into a `$(...)`. A command
    # substitution would run it in a SUBSHELL, so its `FREE_PORT=""` would never
    # reach the assertion below — which would then be reading a value this test
    # set itself and passing no matter what the helper did. (Caught by the
    # mutation round: the substitution form went on passing until an unrelated
    # mutation left a stale port in the parent.)
    FREE_PORT="sentinel-not-cleared"
    if with_free_port 0 true 2>"$WORKDIR/zero.err"; then
        _fail "with_free_port 0 succeeded" "an attempts<1 caller bug must fail loud"
        return 1
    fi
    assert_equals "" "$FREE_PORT" "A rejected attempt count leaves FREE_PORT empty"
    assert_file_contains "$WORKDIR/zero.err" "attempts must be >= 1" \
        "The rejection says what was wrong, not just that something was"
}

# A NON-NUMERIC attempts must fail the same loud way — the arm a `-lt` guard
# alone does not cover.
#
# `[ "$attempts" -lt 1 ]` on a non-numeric argument does not evaluate false, it
# ERRORS (exit 2), and `if` reads that as false — so the guard is skipped, the
# loop's identical comparison errors on every iteration, the body never runs, and
# the function returns 1 with no diagnostic at all. Empty string and a word are
# both checked: empty is the likelier real bug (an unset variable under a caller
# that forgot `set -u`), and it is the case a `*[!0-9]*` pattern alone would miss.
test_non_numeric_attempts_is_rejected() {
    local bad
    for bad in "" "two" "2x" "-1"; do
        FREE_PORT="sentinel-not-cleared"
        if with_free_port "$bad" true 2>"$WORKDIR/nan.err"; then
            _fail "with_free_port '$bad' succeeded" "a non-numeric attempts must fail loud"
            continue
        fi
        assert_equals "" "$FREE_PORT" \
            "attempts='$bad' leaves FREE_PORT empty"
        assert_file_contains "$WORKDIR/nan.err" "with_free_port: attempts must be" \
            "attempts='$bad' explains itself on stderr"
        # The bare `[: integer expression expected` leak is what a shape-blind
        # guard produces; its absence is the point of the fix.
        assert_file_not_contains "$WORKDIR/nan.err" "integer expression expected" \
            "attempts='$bad' does not leak a raw bash test error"
    done
}

# AC2 — the retry logic lives in the lib, never in a copy. #780 exists because a
# second call site once copied the first; the next copy is the thing to prevent
# structurally instead of by review.
#
# The socket call that reads a bound address back is the discriminating token
# (assembled from halves in the test body below, never written whole here — see
# the self-match note). It is what the
# allocate-read-back-close idiom needs and what a bind-and-KEEP server (e.g. the
# stub gateway in validate-token-report.sh, which binds `("127.0.0.1", 0)` and
# then serves on it) does NOT use. That distinction is why the grep keys off it
# rather than off the bind line, which would flag the race-free shape too.
#
# This file never contains the token itself — it is assembled below — so the
# checker cannot self-match (the escaped-fixture-cannot-self-match class).
test_no_second_copy_of_the_idiom() {
    local token hits
    token="get""sockname"
    hits="$(cd "$REPO_ROOT" && command grep -rl "$token" tests/ 2>/dev/null | command sort || true)"
    assert_equals "tests/lib/free-port.sh" "$hits" \
        "The bind-0 allocation idiom lives in exactly ONE file under tests/"
    if [ "$hits" != "tests/lib/free-port.sh" ]; then
        command printf '    files carrying the allocation idiom:\n' >&2
        command printf '      %s\n' $hits >&2
    fi
}

# The real call site routes through the helper. Asserted statically so it holds on
# a host that skips the behavioral suite for want of a runtime.
#
# The count is spelled "$PORT_ATTEMPTS" rather than a literal 2 (#825 item 2). The
# ABSENCE arms below are what give that its teeth: a call site that regressed to a
# literal would still satisfy a `with_free_port` substring check, so the pair —
# contains the variable, does NOT contain the literal — is the claim. They are
# deliberately narrow ("after 2 port attempts", " 2 start_") so that a legitimate
# `with_free_port 3` in a fixture, or prose mentioning the number, cannot trip
# them.
test_the_call_site_uses_the_helper() {
    local gate="$REPO_ROOT/tests/validate-golem-event-listener.sh"

    assert_file_contains "$gate" \
        'with_free_port "$PORT_ATTEMPTS" start_listener' \
        "The behavioral gate starts its listener through the retry helper"
    assert_file_not_contains "$gate" "with_free_port 2 start_listener" \
        "and does not restate the attempt count as a literal"
    assert_file_contains "$gate" \
        "did not start after %s port attempts" \
        "The behavioral gate's diagnostic interpolates the count too"
    assert_file_not_contains "$gate" "did not start after 2 port attempts" \
        "and no call site of it restates the literal"
}

# The diagnostic RENDERS. Everything above checks the format string as SOURCE
# TEXT, which cannot distinguish a working `printf '%s' "$PORT_ATTEMPTS"` from a
# broken one: a swapped argument order, a dropped operand, or a `%d` fed a
# non-numeric override all leave the literal unchanged and satisfy every static
# assertion while printing the wrong thing. The message exists to tell an
# operator how many ports were really tried, so the number reaching the terminal
# is the whole point — and it is the one thing a source grep can never see.
#
# The PRODUCTION statement is executed, not re-typed. Rendering a copy of the
# message here would test the copy: an operand dropped from the real `printf`
# leaves this file's own rendering untouched, so the case would stay green
# against exactly the defect it names. (Observed — that was the first draft.)
#
# So the message is extracted FROM ITS OWN FILE and eval'd — the bytes that ship.
# The gate cannot simply be sourced: it would run a whole second test suite (it
# calls run_test at load). So it is lifted as text instead.
#
# PORT_ATTEMPTS is overridden to a value that CANNOT be confused with the
# default: asserting "2" would pass against a printf that ignored its operand
# and hardcoded 2, which is the tautology this case exists to avoid.
test_attempt_count_renders_into_the_diagnostic() {
    local gate="$REPO_ROOT/tests/validate-golem-event-listener.sh"
    local gate_fn gate_msg

    # The gate's helper, lifted by TEXT RANGE rather than by sourcing the file:
    # sourcing it would execute a whole second test suite (it calls run_test at
    # load), which is both wrong and slow. sed prints the definition from its
    # header to its closing brace.
    gate_fn="$(command sed -n '/^_port_attempts_msg() {/,/^}[[:space:]]*\(#.*\)*$/p' "$gate")"
    assert_not_empty "$gate_fn" \
        "The gate's _port_attempts_msg was found (else nothing below is evidence)"

    # A RANGE extraction fails in BOTH directions, and non-emptiness catches
    # neither. Too short: a body line beginning with `}` ends the range early and
    # captures a truncated fragment. Too long: an end pattern the real brace no
    # longer matches runs on to the NEXT match and swallows everything between.
    #
    # The over-grown direction is the dangerous one, and it is not theoretical —
    # measured here: with the end pattern written `/^}$/`, adding ONE trailing
    # space to the closing brace grew the capture from 3 lines to 56, and the
    # case still PASSED, because the swallowed text happened to parse and still
    # defined the function. A `bash -n` guard alone cannot see that; only a
    # length bound can. This is the end-marker-overgrows-the-region shape, where
    # a moved END delimiter is silent while a moved START one errors loudly.
    #
    # Note `bash -n` cannot see the over-grown direction at all: two complete
    # function definitions concatenated parse exactly as cleanly as one. Only the
    # bound distinguishes them, which is why both guards are here rather than
    # either alone.
    #
    # So: the end pattern tolerates trailing whitespace AND an inline comment on
    # the closing brace (the two ways it plausibly drifts), the capture is
    # bounded to a handful of lines, and the text must parse. A body that
    # legitimately outgrows the bound should raise it deliberately — a visible
    # edit, not a silent swallow. BRE `\(...\)` with `*`, not ERE `(...)?`,
    # because BSD sed on macOS reads the ERE spelling as literals.
    assert_true "[ \"\$(command printf '%s\\n' \"\$gate_fn\" | command wc -l)\" -le 8 ]" \
        "and the capture is BOUNDED — an end pattern that stopped matching would swallow the file"
    assert_true "command printf '%s' \"\$gate_fn\" | bash -n" \
        "and parses as a complete function, so a truncated range fails loud rather than mid-eval"

    gate_msg="$(
        # Consumed by the eval'd production statement below, which shellcheck
        # cannot see into.
        # shellcheck disable=SC2034
        PORT_ATTEMPTS=7
        eval "$gate_fn"
        _port_attempts_msg
    )"

    assert_contains "$gate_msg" "after 7 port attempts" \
        "The behavioral gate's diagnostic renders the ATTEMPT COUNT, not the format string"
    assert_not_contains "$gate_msg" "%s" \
        "and leaves no unsubstituted placeholder"
}

# PORT_ATTEMPTS has ONE home. The interpolation proven above is only worth
# something if the value it reads is defined in the file the call site already
# sources — a second definition in the suite would let them drift apart again,
# which is the exact failure mode #825 item 2 describes.
# The EXTRACTION PATTERN itself, pinned against synthetic fixtures.
#
# test_attempt_count_renders_into_the_diagnostic exercises the sed range
# against the real gate file only, whose closing brace happens to be a bare `}`.
# So the tolerance the pattern was widened to provide — trailing whitespace, an
# inline comment — is currently demonstrated by nothing: a future edit that
# reverted `\(#.*\)*`, or mis-escaped it for another sed flavour, would leave
# every existing assertion green because the real file has no trailing content to
# trip over. The mutations that proved it were run by hand, once, and hand-run
# mutations do not survive into the suite.
#
# These fixtures are that proof, persisted. Each is a three-line function whose
# closing brace is spelled a different plausible way; the correct capture is
# always exactly those three lines. The last case is the DIVERGENCE ARM — a brace
# the pattern must NOT accept — because tolerance that accepted everything would
# pass all three positive cases while capturing to the end of the file.
test_extraction_pattern_tolerates_brace_spellings() {
    local f="$WORKDIR/extract-fixture.sh" got
    local end='/^}[[:space:]]*\(#.*\)*$/'

    # A trailing DECOY function: over-capture has somewhere to run to. Without it
    # a broken end pattern would simply hit EOF at the same 3 lines and every
    # case would pass regardless.
    #
    # The heredoc is UNQUOTED because interpolating `$1` is the point — it is how
    # each brace spelling reaches the fixture. The consequence is that every
    # caller's argument must stay a plain literal: a `$`, a backtick or a `$(...)`
    # in a future spelling would be EXPANDED rather than written, and the fixture
    # would silently no longer contain what the case says it does. The four
    # spellings below are literals; keep them that way.
    _write_fixture() {
        command cat >"$f" <<EOF
target() {
    command printf 'x'
$1
decoy() {
    command printf 'y'
}
EOF
    }

    _write_fixture '}'
    got="$(command sed -n "/^target() {/,$end p" "$f" | command wc -l | command tr -d '[:space:]')"
    assert_equals "3" "$got" "A bare closing brace ends the range"

    _write_fixture '}   '
    got="$(command sed -n "/^target() {/,$end p" "$f" | command wc -l | command tr -d '[:space:]')"
    assert_equals "3" "$got" "Trailing whitespace on the brace still ends it (else the range swallows the decoy)"

    _write_fixture '}  # end of target'
    got="$(command sed -n "/^target() {/,$end p" "$f" | command wc -l | command tr -d '[:space:]')"
    assert_equals "3" "$got" "An inline comment on the brace still ends it"

    # Teeth: the pattern is anchored, so an INDENTED brace is not an end marker.
    # If this captured 3, the pattern would be matching any brace anywhere and
    # the three cases above would prove nothing.
    _write_fixture '    }'
    got="$(command sed -n "/^target() {/,$end p" "$f" | command wc -l | command tr -d '[:space:]')"
    assert_true "[ \"$got\" -gt 3 ]" \
        "An INDENTED brace is not an end marker — the tolerance is not blanket"

    unset -f _write_fixture
}

test_attempt_count_has_one_home() {
    # ANCHORED to the start of the line. An unanchored match is satisfied by the
    # COMMENT explaining the setting, so deleting the assignment while leaving
    # the prose keeps this green — found by mutation, and the exact
    # config-prose-satisfies-its-own-assertion shape this repo has hit before.
    assert_file_contains "$REPO_ROOT/tests/lib/free-port.sh" \
        '^PORT_ATTEMPTS="${PORT_ATTEMPTS:-' \
        "The attempt count is defined in the shared helper, and is env-overridable"
    # The value is REACHABLE, not merely present. Sourcing the helper in a
    # subshell under `set -u` is the same condition every consumer runs under, so
    # an assignment that is commented out, misspelled, or guarded away fails here
    # rather than surfacing as a suite that dies mid-case with no diagnostic.
    assert_true \
        "(set -u; . '$REPO_ROOT/tests/lib/free-port.sh'; [ -n \"\$PORT_ATTEMPTS\" ])" \
        "and sourcing the helper actually defines it"
    # An ASSIGNMENT, not a mention: the consumer must read the value, never set
    # it. Anchored so `"$PORT_ATTEMPTS"` reads cannot match.
    assert_file_not_contains "$REPO_ROOT/tests/validate-golem-event-listener.sh" \
        "^PORT_ATTEMPTS=" "the listener gate reads the count, never redefines it"
}

# The failed-attempt reap must be bounded. A retry loop is exactly where an
# unbounded `wait` bites: the branch runs when the child is alive but never became
# ready, so one SIGTERM plus a bare `wait` hangs on the very case the branch
# exists to handle.
#
# test_reap_escalates_to_sigkill (validate-golem-event-listener.sh) drives the
# production reap down its real SIGKILL branch (#825). This structural check holds
# on a host that skips that suite for want of a runtime.
test_the_reap_is_bounded() {
    # Sliced to the function body: test_exit_codes in the same file polls with the
    # same loop text, so a whole-file match would pass on an unbounded reap.
    local reap
    reap="$(command sed -n '/^_reap_failed_listener() {/,/^}/p' \
        "$REPO_ROOT/tests/validate-golem-event-listener.sh")"
    assert_contains "$reap" "kill -KILL" \
        "The listener gate's reap escalates to SIGKILL rather than waiting forever"
    assert_contains "$reap" 'waited" -lt 50' \
        "and bounds its wait with a poll loop"
}

# The bounded-reap SHAPE, driven for real against a child that ignores SIGTERM —
# the case a poll-then-SIGKILL exists for and a bare `wait` hangs on.
#
# The production reap is not callable from this suite (it is a function in another
# entry point), so this drives an equivalent reap over a genuinely
# SIGTERM-immune process. It proves the shape terminates; test_the_reap_is_bounded
# proves the call site uses it. Neither claim alone is enough.
test_bounded_reap_survives_a_sigterm_ignorer() {
    if python_missing; then
        skip_test "python3 not available"
        return 0
    fi
    command cat >"$WORKDIR/deaf.py" <<'PY'
import signal, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open(sys.argv[1], "w") as fh:
    fh.write("up")
time.sleep(120)
PY
    command rm -f "$WORKDIR/deaf-up"
    command python3 "$WORKDIR/deaf.py" "$WORKDIR/deaf-up" >/dev/null 2>&1 &
    local pid=$! waited=0
    while [ ! -s "$WORKDIR/deaf-up" ]; do
        command kill -0 "$pid" 2>/dev/null || break
        command sleep 0.1
        waited=$((waited + 1))
        [ "$waited" -gt 50 ] && break
    done
    if [ ! -s "$WORKDIR/deaf-up" ]; then
        command kill -9 "$pid" 2>/dev/null || true
        _fail "could not start a SIGTERM-ignoring child"
        return 1
    fi

    # A short bound (1s, not 5s) keeps the case fast; the shape is what is under
    # test, not the constant.
    command kill "$pid" 2>/dev/null || true
    local polled=0 escalated=""
    while [ "$polled" -lt 10 ]; do
        command kill -0 "$pid" 2>/dev/null || break
        command sleep 0.1
        polled=$((polled + 1))
    done
    if command kill -0 "$pid" 2>/dev/null; then
        escalated="yes"
        command kill -KILL "$pid" 2>/dev/null || true
    fi
    wait "$pid" 2>/dev/null || true

    assert_equals "yes" "$escalated" \
        "SIGTERM alone did NOT stop it — the fixture really is signal-immune, so this case has teeth"
    assert_true "! command kill -0 $pid 2>/dev/null" \
        "The bounded reap terminated it instead of blocking forever"
}

# REGRESSION (found in CI, not by review). A retry fixture squats a port with a
# socket that listen()s, so a probe's TCP connect SUCCEEDS and then blocks
# forever on a response that never arrives. An unbounded `curl` in the readiness
# poll therefore turns a bounded 50-iteration loop into an infinite one:
# start_listener never returns, the suite hangs, and CI cancels the job at 15
# minutes with orphan curl/python3 processes and no attribution.
#
# Measured on this branch: with the bound removed the gate had to be killed at
# 90s; with it, the same suite finishes in ~5.5s.
#
# Two independent properties, because bounding alone is not enough:
#   * BOUNDED — every probe carries --max-time, so no single probe can outlive
#     the loop that owns it;
#   * IDENTITY-CHECKED — readiness requires the "ok" BODY, not merely a
#     successful connect. Whoever holds a contended port may be a listening
#     socket that is not this listener, and accepting "something answered" as
#     "our listener is up" would return success for a port we never won — the
#     retry would never fire and the test would talk to a stranger.
test_readiness_probe_cannot_hang() {
    local gate="$REPO_ROOT/tests/validate-golem-event-listener.sh"
    local unbounded
    # Every curl in the gate must be bounded. Counting the UNBOUNDED ones (rather
    # than asserting a fixed number of bounded ones) keeps the check correct when
    # a curl is added or removed.
    unbounded="$(command grep -c 'curl -s [^-]' "$gate" || true)"
    assert_equals "0" "$unbounded" \
        "No unbounded curl in the listener gate — one can block forever on a squatted port"
    assert_file_contains "$gate" "max-time 2" \
        "The readiness poll itself is bounded"
    assert_file_contains "$gate" 'ok\*) return 0' \
        "Readiness requires the ok BODY, so another process holding the port is not mistaken for ours"
}

run_test test_free_port_allocates_a_bindable_port "free_port yields a bindable port"
run_test test_missing_runtime_fails_loud "Absent python3 fails loud, never an empty port"
run_test test_retry_recovers_from_an_occupied_port "Retry recovers from a genuinely occupied port"
run_test test_single_attempt_fails_on_the_same_fixture "attempts=1 fails on the same fixture (teeth)"
run_test test_port_is_appended_after_leading_args "Port is appended after the caller's args"
run_test test_zero_attempts_is_rejected "attempts<1 is rejected"
run_test test_non_numeric_attempts_is_rejected "Non-numeric attempts fails loud, not silently"
run_test test_no_second_copy_of_the_idiom "No second copy of the allocation idiom"
run_test test_the_call_site_uses_the_helper "The call site routes through the helper"
run_test test_attempt_count_has_one_home "The attempt count is defined once, in the shared helper"
run_test test_attempt_count_renders_into_the_diagnostic "The attempt count RENDERS into the diagnostic"
run_test test_extraction_pattern_tolerates_brace_spellings "The extraction pattern handles every brace spelling (and only those)"
run_test test_the_reap_is_bounded "The failed-attempt reap is bounded, not a bare wait"
run_test test_bounded_reap_survives_a_sigterm_ignorer "A bounded reap terminates on a SIGTERM-ignoring child"
run_test test_readiness_probe_cannot_hang "The readiness probe is bounded and identity-checked"

generate_report
