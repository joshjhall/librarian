#!/usr/bin/env bash
# Every pre-scan strips the same characters from a line it echoes back (#1024).
#
# A pre-scan handed a diff refuses it and prints the offending line. That line is
# untrusted, so the bash fallbacks strip the control and invisible format
# characters listed in _PRESCAN_BIDI_BYTES. The list is copied into each script,
# because the plugins install separately and cannot source one file. #1024 found
# U+061C, U+2060 and the C1 controls missing from all 22 copies at once.
#
# So this gate RUNS each copy on a line holding every character of the set, and
# names the ones that survive. The set is written out here on its own, not read
# from the scripts: dropping an entry from any one copy fails. Scripts are found
# by the function that does the echo, so a new pre-scan is covered when it lands.
#
# The python twin strips by category (isprintable), and must print the same line,
# cut at the same length.
# That shows it covers this set. It does NOT show the set is complete: python
# drops more of category Cf than the list holds, and no case here compares that.
#
# bin/label-vocab-reconcile.sh, bin/regression-tier.sh and
# plugins/workflow/scripts/ci-wait.sh use the same set for other output. Their
# own suites hold the exhaustive case for each.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "Pre-scan control/format character strip (#1024)"

# A vacuity guard, not a census: discovery that finds fewer is broken.
MIN_EXPECTED=22

REAL_BASH="$(command -v bash)"
WORKDIR="$(command mktemp -d)"
trap 'command rm -rf "$WORKDIR"' EXIT

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# "<code point> <octal UTF-8>" for the whole set.
SET=()
# C0 but NUL (bash cannot hold it), TAB (kept) and LF (ends the line), and DEL.
for _i in 001 002 003 004 005 006 007 010 013 014 015 016 017 020 021 022 023 \
    024 025 026 027 030 031 032 033 034 035 036 037 177; do
    SET+=("C0-${_i} \\${_i}")
done
for _i in 0 1 2 3; do
    for _j in 0 1 2 3 4 5 6 7; do
        SET+=("C1-2${_i}${_j} \\302\\2${_i}${_j}")
    done
done
SET+=('U+061C \330\234' 'U+2060 \342\201\240' 'U+FEFF \357\273\277'
    'U+200B \342\200\213' 'U+200C \342\200\214' 'U+200D \342\200\215'
    'U+200E \342\200\216' 'U+200F \342\200\217' 'U+202A \342\200\252'
    'U+202B \342\200\253' 'U+202C \342\200\254' 'U+202D \342\200\255'
    'U+202E \342\200\256' 'U+2066 \342\201\246' 'U+2067 \342\201\247'
    'U+2068 \342\201\250' 'U+2069 \342\201\251')

# NAMES[i] / CHARS[i] — each member as a label and as real bytes. The line puts
# a marker after each one, plus a tab, e-acute and a CJK character that must
# survive.
NAMES=()
CHARS=()
KEPT="$(command printf '\t\303\251\346\227\245')"
LINE="diff --git a/$KEPT"
WANT="  Offending line: diff --git a/$KEPT"
# Assigned by `printf -v`, which shellcheck 0.11 cannot see through `command`.
_c=""
for _e in "${SET[@]}"; do
    # shellcheck disable=SC2059 # the format IS the octal escape
    command printf -v _c "${_e#* }"
    NAMES+=("${_e%% *}")
    CHARS+=("$_c")
    LINE="${LINE}${_c}."
    WANT="${WANT}."
done
LIST="$WORKDIR/list.txt"
command printf '%s\n' "$LINE" >"$LIST"

# list_sites — every script that echoes an offending line back. Spelled as a
# `find` over plugins so tests/lib/narrow.sh always runs this gate.
list_sites() {
    command find "$REPO_ROOT/plugins" -name '*.sh' \
        -exec grep -l '^assert_file_list_shape() {' {} + | command sort
}

# run_site <cmd> [arg...] — ERR and RC from running it on LIST. LIST goes in
# twice because drift-detect and plan-lens take a second file.
run_site() {
    RC=0
    ERR="$(cd "$WORKDIR" && /usr/bin/env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
        PATTERNS_FORCE_BASH=1 PLAN_LENS_FORCE_BASH=1 SIZING_FORCE_BASH=1 \
        PYTHONIOENCODING=utf-8 PYTHONUTF8=1 \
        "$@" 2>&1 >/dev/null)" || RC=$?
    OFFENDING="$(command printf '%s\n' "$ERR" | command grep -a '^  Offending line: ' || true)"
}

test_set_is_complete() {
    assert_equals "79" "${#CHARS[@]}" \
        "the fixture holds 29 C0 controls, DEL, 32 C1 controls and 17 format characters"
}

test_every_bash_site_strips_the_set() {
    local site rel i left count=0
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "1" "$RC" "$rel: refuses the diff"
        left=""
        i=0
        while [ "$i" -lt "${#CHARS[@]}" ]; do
            case "$OFFENDING" in *"${CHARS[i]}"*) left="$left ${NAMES[i]}" ;; esac
            i=$((i + 1))
        done
        assert_equals "" "$left" "$rel: no listed character survives"
        assert_equals "$WANT" "$OFFENDING" "$rel: everything else is kept"
    done < <(list_sites)
    assert_true "[ $count -ge $MIN_EXPECTED ]" \
        "found $count scripts that echo a line (floor $MIN_EXPECTED)"
}

# Deleting one sequence can join the bytes either side into another: here
# \302 + U+200B + \233 becomes U+009B, a CSI. One pass would let it through.
test_every_bash_site_strips_rejoined_bytes() {
    local site rel save="$LIST" count=0
    LIST="$WORKDIR/rejoin.txt"
    command printf 'diff --git a\302\342\200\213\233b\n' >"$LIST"
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "  Offending line: diff --git ab" "$OFFENDING" \
            "$rel: a sequence formed by the strip is stripped too"
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
}

# An invalid byte must not empty the line, which is what BSD tr and sed do with it
# outside LC_ALL=C. A long line is cut, because the strip loop is quadratic.
test_every_bash_site_handles_invalid_and_long_lines() {
    local site rel save="$LIST" count=0 long invalid="$WORKDIR/invalid.txt" big="$WORKDIR/long.txt"
    local wide="$WORKDIR/wide.txt" accents
    command printf 'diff --git a\377b\n' >"$invalid"
    command printf -v long '%05000d' 0
    command printf 'diff --git %s\n' "$long" >"$big"
    # 494 two-byte characters and half of the next one fill the 989 bytes left
    # after "diff --git ".
    accents="$(command printf '%0494d' 0)"
    accents="${accents//0/$(command printf '\303\251')}"
    command printf 'diff --git %s%s\n' "$accents" "$accents" >"$wide"
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        LIST="$invalid"
        run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "1" "$RC" "$rel: refuses a diff holding an invalid byte"
        assert_equals "$(command printf '  Offending line: diff --git a\377b')" "$OFFENDING" \
            "$rel: an invalid byte does not empty the line"
        LIST="$big"
        run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "1" "$RC" "$rel: refuses a diff with a long line"
        assert_equals "  Offending line: diff --git ${long:0:989}" "$OFFENDING" \
            "$rel: the echoed line is cut to 1000 characters"
        LIST="$wide"
        run_site /usr/bin/env LC_ALL=C "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "  Offending line: diff --git ${accents}$(command printf '\303')" "$OFFENDING" \
            "$rel: in a C locale the cut is at 1000 bytes"
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
}

# The cut counts characters, and comes before the strip: the line holds one
# listed character inside the first 1000, so 999 are left. Bash counts
# characters only in a UTF-8 locale.
test_both_runtimes_cut_characters_then_strip() {
    local site rel loc utf8="" save="$LIST" count=0 py=1 accent accents want
    accent="$(command printf '\303\251')"
    for loc in C.UTF-8 en_US.UTF-8; do
        # shellcheck disable=SC2016 # expanded by the inner bash
        if [ "$(LC_ALL="$loc" "$REAL_BASH" -c 'echo "${#1}"' _ "$accent" 2>/dev/null)" = 1 ]; then
            utf8="$loc"
            break
        fi
    done
    if [ -z "$utf8" ]; then
        skip_test "no UTF-8 locale"
        return 0
    fi
    command python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null || py=0
    accents="$(command printf '%0988d' 0)"
    accents="${accents//0/$accent}"
    want="  Offending line: diff --git ${accents}"
    LIST="$WORKDIR/order.txt"
    command printf 'diff --git \342\200\256%s%s\n' "$accents" "$accents" >"$LIST"
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        run_site /usr/bin/env LC_ALL="$utf8" "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "$want" "$OFFENDING" "$rel: cuts at 1000 characters, then strips"
        [ "$py" = 1 ] && [ -f "${site%.sh}.py" ] || continue
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "$want" "$OFFENDING" "${rel%.sh}.py: cuts at 1000 characters, then strips"
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
}

# GNU tr and sed work on bytes in any locale, so no input shows a missing
# LC_ALL=C on Linux. Read the source instead: both stages must set it.
test_every_bash_site_strips_bytewise() {
    local site rel stages count=0
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        stages="$(command grep -E "command (tr -d '.000-.010|sed .*_PRESCAN_BIDI_BYTES)" "$site" || true)"
        assert_equals "2" "$(command printf '%s\n' "$stages" | command grep -c 'LC_ALL=C command ' || true)" \
            "$rel: the tr and the sed stage both set LC_ALL=C"
        assert_equals "" "$(command printf '%s\n' "$stages" | command grep -v 'LC_ALL=C command ' || true)" \
            "$rel: no strip stage runs in the caller's locale"
    done < <(list_sites)
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
}

test_python_twins_print_the_same_line() {
    local site rel save="$LIST" count=0 big="$WORKDIR/long-py.txt" zeros
    local invalid="$WORKDIR/invalid-py.txt" set_list="$WORKDIR/set-py.txt"
    # Without the CR: python reads the list with universal newlines, so a lone CR
    # ends the line there, before the strip sees it. Bash keeps reading.
    command printf '%s\n' "${LINE//$'\r'./}" >"$set_list"
    command printf 'diff --git a\377b\n' >"$invalid"
    command printf -v zeros '%05000d' 0
    command printf 'diff --git %s\n' "$zeros" >"$big"
    if ! command python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    while IFS= read -r site; do
        # pre-review-gates.sh has no python twin.
        [ -f "${site%.sh}.py" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        LIST="$set_list"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "${WANT%.}" "$OFFENDING" "${rel%.sh}.py: prints the line the bash half prints"
        LIST="$big"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "  Offending line: diff --git ${zeros:0:989}" "$OFFENDING" \
            "${rel%.sh}.py: cuts a long line where the bash half does"
        LIST="$invalid"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "1" "$RC" "${rel%.sh}.py: refuses a diff holding an invalid byte"
        assert_equals "$(command printf '  Offending line: diff --git a\357\277\275b')" "$OFFENDING" \
            "${rel%.sh}.py: prints an invalid byte as U+FFFD"
        LIST="$save"
    done < <(list_sites)
    assert_true "[ $count -ge $((MIN_EXPECTED - 1)) ]" \
        "ran $count python twins (floor $((MIN_EXPECTED - 1)))"
}

run_test test_set_is_complete "The fixture holds the whole set"
run_test test_every_bash_site_strips_the_set "Every bash pre-scan strips every listed character"
run_test test_every_bash_site_strips_rejoined_bytes "Every bash pre-scan strips a sequence its own strip forms"
run_test test_every_bash_site_handles_invalid_and_long_lines "Every bash pre-scan keeps an invalid byte's line and cuts a long one"
run_test test_both_runtimes_cut_characters_then_strip "Both runtimes cut at 1000 characters, then strip"
run_test test_every_bash_site_strips_bytewise "Every bash pre-scan strips in the C locale"
run_test test_python_twins_print_the_same_line "Every python twin prints the same line"

generate_report
