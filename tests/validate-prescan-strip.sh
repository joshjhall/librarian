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
# That shows it covers this set. A second case shows the set is complete: it feeds
# both halves every code point python calls Cf, and what bash keeps must be
# exactly CF_KEPT, the visible characters left out on purpose (#1807).
#
# bin/label-vocab-reconcile.sh, bin/regression-tier.sh and
# plugins/workflow/scripts/ci-wait.sh use the same set for other output. Their
# own suites hold the exhaustive case for each, and one case here holds their
# lists to the same Cf rule.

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
# The rest of the invisible Cf characters (#1807).
SET+=('U+00AD \302\255' 'U+180E \341\240\216'
    'U+2061 \342\201\241' 'U+2062 \342\201\242' 'U+2063 \342\201\243'
    'U+2064 \342\201\244' 'U+206A \342\201\252' 'U+206B \342\201\253'
    'U+206C \342\201\254' 'U+206D \342\201\255' 'U+206E \342\201\256'
    'U+206F \342\201\257' 'U+FFF9 \357\277\271' 'U+FFFA \357\277\272'
    'U+FFFB \357\277\273' 'U+1BCA0 \360\233\262\240' 'U+1BCA1 \360\233\262\241'
    'U+1BCA2 \360\233\262\242' 'U+1BCA3 \360\233\262\243'
    'U+1D173 \360\235\205\263' 'U+1D174 \360\235\205\264'
    'U+1D175 \360\235\205\265' 'U+1D176 \360\235\205\266'
    'U+1D177 \360\235\205\267' 'U+1D178 \360\235\205\270'
    'U+1D179 \360\235\205\271' 'U+1D17A \360\235\205\272')
# The tag block, U+E0000-E007F, by its last two octal bytes. Whole, though a few
# of its code points are unassigned: they are invisible too, and python drops them.
for _i in 200 201; do
    for _j in 2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7}; do
        SET+=("TAG-${_i}-${_j} \\363\\240\\${_i}\\${_j}")
    done
done

# Every Cf character the bash halves KEEP, as hex code points, and why. The rule
# is what a reader sees: a character that draws nothing is stripped, and one that
# draws something, or arranges what is drawn, is text. A Cf character missing
# from both this list and SET fails test_cf_gap_is_only_the_recorded_one. The rule
# is about Cf only: the variation selectors are category Mn and have their own
# rule, at VS_IN below (#1828).
CF_KEPT=(
    # Arabic signs drawn around or under a number, and the end-of-ayah mark.
    600 601 602 603 604 605 6DD 890 891 8E2
    # Syriac abbreviation mark: a line drawn over the letters.
    70F
    # Kaithi number signs.
    110BD 110CD
    # Egyptian hieroglyph controls: they stack and join visible signs, so the
    # text reads differently without them.
    13430 13431 13432 13433 13434 13435 13436 13437 13438 13439 1343A 1343B
    1343C 1343D 1343E 1343F
)

# NAMES[i] / CHARS[i] — each member as a label and as real bytes. The line puts
# a marker after each one, plus a tab, e-acute, a CJK character and others that
# must survive.
NAMES=()
CHARS=()
# The rest are neighbours of the set, one step past either end of a range: a range
# that grew by one would delete one of them. KEPT has the ones both runtimes print:
# U+00AC, U+00AE, U+061B, U+061D, U+180D, U+180F, U+2010, U+2070, U+FFFC, U+1BC9F,
# U+1D172 and U+1D17B, plus U+FDFF and U+FE10 either side of the selectors.
KEPT="$(command printf '\t\303\251\346\227\245\302\256\341\240\217\342\201\260\357\277\274')"
KEPT="$KEPT$(command printf '\360\233\262\237\360\235\205\273\357\267\277\357\270\220')"
KEPT="$KEPT$(command printf '\302\254\330\233\330\235\341\240\215\342\200\220\360\235\205\262')"
# The other neighbours are spaces, separators or unassigned, which python drops and
# bash keeps: U+00A0, U+200A, U+2029, U+202F, U+205F, U+2065, U+FEFE, U+FF00,
# U+FFF8, U+1BCA4, U+DFFFF and U+E0080, plus U+E00FF and U+E01F0 either side of
# the supplementary selectors.
KEPT_BASH="$(command printf '\302\240\342\200\212\342\200\251\342\200\257\342\201\237\342\201\245')"
KEPT_BASH="$KEPT_BASH$(command printf '\357\273\276\357\274\200\357\277\270\360\233\262\244')"
KEPT_BASH="$KEPT_BASH$(command printf '\363\237\277\277\363\240\202\200\363\240\203\277\363\240\207\260')"
# Two lines, because a pre-scan keeps 1000 bytes of one in a C locale. The tag
# block has the second to itself. Not named LINES: bash sets that on a terminal.
FIXTURE_LINES=("diff --git a/$KEPT" "diff --git a/$KEPT")
WANTS=("  Offending line: diff --git a/$KEPT" "  Offending line: diff --git a/$KEPT")
# Assigned by `printf -v`, which shellcheck 0.11 cannot see through `command`.
_c=""
for _e in "${SET[@]}"; do
    # shellcheck disable=SC2059 # the format IS the octal escape
    command printf -v _c "${_e#* }"
    NAMES+=("${_e%% *}")
    CHARS+=("$_c")
    _i=0
    case "$_e" in TAG-*) _i=1 ;; esac
    FIXTURE_LINES[_i]="${FIXTURE_LINES[_i]}${_c}."
    WANTS[_i]="${WANTS[_i]}."
done
LISTS=("$WORKDIR/list.txt" "$WORKDIR/list-tags.txt")
for _i in 0 1; do
    command printf '%s\n' "${FIXTURE_LINES[_i]}" >"${LISTS[_i]}"
done
LIST="${LISTS[0]}"

# The cut counts characters, and comes before the strip: this line holds one
# listed character inside the first 1000, so 999 are left. Both runtimes use it.
ORDER_LIST="$WORKDIR/order.txt"
ACCENT="$(command printf '\303\251')"
ACCENTS="$(command printf '%0988d' 0)"
ACCENTS="${ACCENTS//0/$ACCENT}"
ORDER_WANT="  Offending line: diff --git ${ACCENTS}"
command printf 'diff --git \342\200\256%s%s\n' "$ACCENTS" "$ACCENTS" >"$ORDER_LIST"

# The variation selectors (#1828): U+E0100-E01EF and any run of two or more go,
# and one U+FE00-FE0F stays if it directly follows a visible character, because
# it can change how an emoji or CJK character is drawn. VS_IN[i] is a line's text
# in octal; VS_DEL[i] is what a site that deletes leaves, VS_REP[i] what a site
# that puts `?` leaves, with each run of `?` squeezed to one. Line 0 holds the
# rules, lines 1 and 2 every supplementary selector alone, line 3 the fillers.
VS_IN=('' '' '' '')
VS_DEL=('' '' '' '')
VS_REP=('' '' '' '')
# vs_case <line> <in> <deleted> <replaced>
vs_case() {
    VS_IN[$1]="${VS_IN[$1]}$2."
    VS_DEL[$1]="${VS_DEL[$1]}$3."
    VS_REP[$1]="${VS_REP[$1]}$4."
}
VS_COUNT=0
for _i in 20{0,1,2,3,4,5,6,7} 21{0,1,2,3,4,5,6,7}; do
    vs_case 0 "e\\357\\270\\$_i" "e\\357\\270\\$_i" "e\\357\\270\\$_i"
    vs_case 0 " \\357\\270\\$_i" ' ' ' ?'
    VS_COUNT=$((VS_COUNT + 1))
done
for _i in 204 205 206 207; do
    for _j in 2{0,1,2,3,4,5,6,7}{0,1,2,3,4,5,6,7}; do
        [ "$_i$_j" -lt 207260 ] || continue
        _k=1
        [ "$_i" -lt 206 ] || _k=2
        vs_case "$_k" "\\363\\240\\$_i\\$_j" '' '?'
        VS_COUNT=$((VS_COUNT + 1))
    done
done
# Runs: one range, both ranges in each order, and three long.
vs_case 0 'a\357\270\217\357\270\217' 'a' 'a?'
vs_case 0 'b\357\270\217\363\240\204\200' 'b' 'b?'
vs_case 0 'c\363\240\207\257\357\270\200' 'c' 'c?'
vs_case 0 'd\363\240\204\200\363\240\205\200' 'd' 'd?'
vs_case 0 'f\357\270\200\357\270\201\357\270\202' 'f' 'f?'
vs_case 0 '\t\357\270\217' '\t' ' ?'
# Beside another stripped character. A site that deletes judges the text that is
# left, so a run split by U+200B is a run. A site that replaces judges the text it
# was given, where only the first of the two follows a visible character.
vs_case 0 'g\357\270\217\342\200\213\357\270\216' 'g' 'g\357\270\217?'
vs_case 0 'h\357\270\217\342\200\213\363\240\204\200' 'h' 'h\357\270\217?'
vs_case 0 'i\342\200\213\357\270\217' 'i\357\270\217' 'i?'
vs_case 0 'j\033\357\270\217' 'j\357\270\217' 'j?'
# An emoji joined by U+200D keeps its selector: heart, U+FE0F, U+200D, fire.
vs_case 0 '\342\235\244\357\270\217\342\200\215\360\237\224\245' \
    '\342\235\244\357\270\217\360\237\224\245' '\342\235\244\357\270\217?\360\237\224\245'
# Alternating with a character that prints but draws nothing is a run: U+034F.
vs_case 0 'k\315\217\357\270\217\315\217\357\270\200' 'k' 'k?'
# In octal, the Unicode spaces, which a selector cannot attach to and python drops,
# and the fillers: characters that print but draw nothing.
VS_SPACES=('\302\240' '\341\232\200' '\342\200\'2{00,01,02,03,04,05,06,07,10,11,12,50,51,57}
    '\342\201\237' '\343\200\200')
VS_FILLERS=('\315\217' '\341\205\237' '\341\205\240' '\341\236\264' '\341\236\265'
    '\341\240\213' '\341\240\214' '\341\240\215' '\341\240\217' '\342\240\200'
    '\343\205\244' '\357\276\240' '\360\226\277\244' '\360\235\205\231')
# The fillers (#1837): one alone stays, because real Mongolian, Korean and braille
# text has it. A run of two or more goes, in any mix with the selectors.
_k="${VS_FILLERS[${#VS_FILLERS[@]} - 1]}"
_j=''
for _i in "${VS_FILLERS[@]}"; do
    vs_case 3 "e$_i" "e$_i" "e$_i"
    vs_case 3 "f$_i$_i" 'f' 'f?'
    vs_case 3 "g$_k$_i" 'g' 'g?'
    vs_case 3 "h\\357\\270\\217$_i" 'h' 'h?'
    vs_case 3 "i$_i\\363\\240\\204\\200" 'i' 'i?'
    vs_case 3 "m\\363\\240\\204\\200$_i" 'm' 'm?'
    _k="$_i"
    _j="$_j$_i"
done
vs_case 3 "j$_j" 'j' 'j?'
# Split by U+200B: a run at a site that deletes, two single ones at one that replaces.
vs_case 3 'k\315\217\342\200\213\342\240\200' 'k' 'k\315\217?\342\240\200'
# Split by a space or a visible character: not a run, so both stay.
vs_case 3 'l\341\205\237 \341\205\237m\341\205\237' 'l\341\205\237 \341\205\237m\341\205\237' \
    'l\341\205\237 \341\205\237m\341\205\237'
# x, a space or a filler, and a U+FE0F, and what is left at a site that deletes, in
# python, and at a site that puts `?`. After a filler, the two are a run.
BLANK_IN='' BLANK_DEL='' BLANK_PY='' BLANK_REP=''
for _i in "${VS_SPACES[@]}"; do
    BLANK_IN="${BLANK_IN}x$_i\\357\\270\\217."
    BLANK_DEL="${BLANK_DEL}x$_i."
    BLANK_PY="${BLANK_PY}x."
    BLANK_REP="${BLANK_REP}x$_i?."
done
for _i in "${VS_FILLERS[@]}"; do
    BLANK_IN="${BLANK_IN}x$_i\\357\\270\\217."
    BLANK_DEL="${BLANK_DEL}x."
    BLANK_PY="${BLANK_PY}x."
    BLANK_REP="${BLANK_REP}x?."
done
# Two fillers either side of U+00A0 are not a run. Python drops the space, which
# would make them one, so it drops them too.
_i='\315\217\302\240\342\240\200'
BLANK_IN="${BLANK_IN}y$_i."
BLANK_DEL="${BLANK_DEL}y$_i."
BLANK_PY="${BLANK_PY}y."
BLANK_REP="${BLANK_REP}y$_i."
# shellcheck disable=SC2059 # the format IS the octal escape
command printf "diff --git a/$BLANK_IN\n" >"$WORKDIR/blanks.txt"
for _i in 0 1 2 3; do
    # shellcheck disable=SC2059 # the format IS the octal escape
    command printf "diff --git a/${VS_IN[_i]}\n" >"$WORKDIR/vs-$_i.txt"
done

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
    local i
    assert_equals "234" "${#CHARS[@]}" \
        "the fixture holds 29 C0 controls, DEL, 32 C1 controls, 44 format characters and 128 tags"
    for i in 0 1; do
        assert_true "[ $(command wc -c <"${LISTS[i]}") -le 1000 ]" \
            "fixture line $i is not cut in a C locale"
    done
}

test_every_bash_site_strips_the_set() {
    local site rel i n left save="$LIST" count=0
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        for n in 0 1; do
            LIST="${LISTS[n]}"
            run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
            assert_equals "1" "$RC" "$rel: refuses the diff (line $n)"
            left=""
            i=0
            while [ "$i" -lt "${#CHARS[@]}" ]; do
                case "$OFFENDING" in *"${CHARS[i]}"*) left="$left ${NAMES[i]}" ;; esac
                i=$((i + 1))
            done
            assert_equals "" "$left" "$rel: no listed character survives (line $n)"
            assert_equals "${WANTS[n]}" "$OFFENDING" "$rel: everything else is kept (line $n)"
        done
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" \
        "found $count scripts that echo a line (floor $MIN_EXPECTED)"
}

# The neighbours python drops cannot sit in the shared lines, so they get their own.
test_every_bash_site_keeps_the_other_neighbours() {
    local site rel save="$LIST" count=0
    LIST="$WORKDIR/neighbours.txt"
    command printf 'diff --git a/%s\n' "$KEPT_BASH" >"$LIST"
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "  Offending line: diff --git a/$KEPT_BASH" "$OFFENDING" \
            "$rel: keeps the neighbours that only python drops"
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
}

# Deleting one sequence can join the bytes either side into another: here
# \302 + U+200B + \233 becomes U+009B, a CSI. One pass would let it through. The
# others are split by a run of selectors (#1828) and of fillers (#1837), which go
# after that loop.
test_every_bash_site_strips_rejoined_bytes() {
    local site rel save="$LIST" count=0
    LIST="$WORKDIR/rejoin.txt"
    command printf 'diff --git a\302\342\200\213\233\302\357\270\217\357\270\217\233\302\315\217\342\240\200\233b\n' >"$LIST"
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

# Bash counts characters only in a UTF-8 locale.
test_every_bash_site_cuts_characters_then_strips() {
    local site rel loc utf8="" save="$LIST" count=0
    for loc in C.UTF-8 en_US.UTF-8; do
        # shellcheck disable=SC2016 # expanded by the inner bash
        if [ "$(LC_ALL="$loc" "$REAL_BASH" -c 'echo "${#1}"' _ "$ACCENT" 2>/dev/null)" = 1 ]; then
            utf8="$loc"
            break
        fi
    done
    if [ -z "$utf8" ]; then
        skip_test "no UTF-8 locale"
        return 0
    fi
    LIST="$ORDER_LIST"
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        run_site /usr/bin/env LC_ALL="$utf8" "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "$ORDER_WANT" "$OFFENDING" "$rel: cuts at 1000 characters, then strips"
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
    local invalid="$WORKDIR/invalid-py.txt"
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
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "${WANTS[0]}" "$OFFENDING" "${rel%.sh}.py: prints the line the bash half prints"
        LIST="${LISTS[1]}"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "${WANTS[1]}" "$OFFENDING" "${rel%.sh}.py: prints the tag line the bash half prints"
        LIST="$big"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "  Offending line: diff --git ${zeros:0:989}" "$OFFENDING" \
            "${rel%.sh}.py: cuts a long line where the bash half does"
        LIST="$ORDER_LIST"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "$ORDER_WANT" "$OFFENDING" "${rel%.sh}.py: cuts at 1000 characters, then strips"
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

# The python twin drops all of Cf, by category. Bash drops a list, so a character
# missing from it, or one a later Unicode adds, passes unseen. Feed both halves
# every code point THIS python calls Cf plus CF_KEPT (an older python may not know
# the newest of those), and require bash to keep CF_KEPT and nothing else.
test_cf_gap_is_only_the_recorded_one() {
    local site rel save="$LIST" count=0 half label char list kept py_kept want have
    local lists=("$WORKDIR/cf-0.txt" "$WORKDIR/cf-1.txt" "$WORKDIR/cf-2.txt")
    if ! command python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
        skip_test "python3 >= 3.11 unavailable"
        return 0
    fi
    # Writes the three input lines, each under 1000 bytes, and a table of
    # "<hex> <character>".
    command python3 -I -X utf8 - "$WORKDIR" "${CF_KEPT[@]}" <<'PY'
import sys
import unicodedata

out, kept = sys.argv[1], {int(h, 16) for h in sys.argv[2:]}
cps = sorted(kept | {c for c in range(0x110000) if unicodedata.category(chr(c)) == "Cf"})
size = -(-len(cps) // 3)
for i in range(3):
    line = "diff --git a/" + "".join(chr(c) + "." for c in cps[i * size : (i + 1) * size]) + "\n"
    if len(line.encode()) > 1000:
        sys.exit(f"cf line {i} is over 1000 bytes: use more lines")
    with open(f"{out}/cf-{i}.txt", "w", encoding="utf-8") as f:
        f.write(line)
with open(f"{out}/cf-table.txt", "w", encoding="utf-8") as f:
    f.writelines(f"{c:X} {chr(c)}\n" for c in cps)
PY
    have="$(command wc -l <"$WORKDIR/cf-table.txt")"
    assert_true "[ $have -ge 150 ]" "python knows $((have)) Cf characters (floor 150)"
    want="$(command printf '%s\n' "${CF_KEPT[@]}" | command sort)"
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        kept=""
        py_kept=""
        for list in "${lists[@]}"; do
            LIST="$list"
            for half in sh py; do
                if [ "$half" = sh ]; then
                    run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
                else
                    # pre-review-gates.sh has no python twin.
                    [ -f "${site%.sh}.py" ] || continue
                    run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
                fi
                assert_contains "$OFFENDING" "  Offending line: diff --git a/" \
                    "$rel ($half): echoes ${list##*/}"
                while IFS=' ' read -r label char; do
                    case "$OFFENDING" in *"$char"*) ;; *) continue ;; esac
                    if [ "$half" = sh ]; then
                        kept="$kept$label"$'\n'
                    else
                        py_kept="$py_kept $label"
                    fi
                done <"$WORKDIR/cf-table.txt"
            done
        done
        assert_equals "$want" "$(command printf '%s' "$kept" | command sort)" \
            "$rel: keeps exactly the Cf characters CF_KEPT records"
        assert_equals "" "$py_kept" "$rel: its python twin keeps no Cf character"
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
}

test_every_site_applies_the_selector_rule() {
    local site rel save="$LIST" count=0 i want py=1
    assert_equals "256" "$VS_COUNT" "the fixture holds every variation selector"
    assert_equals "14" "${#VS_FILLERS[@]}" "the fixture holds every filler"
    for i in 0 1 2 3; do
        assert_true "[ $(command wc -c <"$WORKDIR/vs-$i.txt") -le 1000 ]" \
            "selector line $i is not cut in a C locale"
    done
    command python3 -I -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null || py=0
    while IFS= read -r site; do
        [ -n "$site" ] || continue
        count=$((count + 1))
        rel="${site#"$REPO_ROOT"/plugins/}"
        for i in 0 1 2 3; do
            LIST="$WORKDIR/vs-$i.txt"
            # shellcheck disable=SC2059 # the format IS the octal escape
            want="$(command printf "  Offending line: diff --git a/${VS_DEL[i]}")"
            run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
            assert_equals "$want" "$OFFENDING" "$rel: applies the selector rule (line $i)"
            [ "$py" = 1 ] && [ -f "${site%.sh}.py" ] || continue
            run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
            assert_equals "$want" "$OFFENDING" "${rel%.sh}.py: applies the selector rule (line $i)"
        done
        LIST="$WORKDIR/blanks.txt"
        # shellcheck disable=SC2059 # as above
        want="$(command printf "  Offending line: diff --git a/$BLANK_DEL")"
        run_site "$REAL_BASH" "$site" "$LIST" "$LIST"
        assert_equals "$want" "$OFFENDING" "$rel: strips a selector after a space or a filler"
        [ "$py" = 1 ] && [ -f "${site%.sh}.py" ] || continue
        # shellcheck disable=SC2059 # as above
        want="$(command printf "  Offending line: diff --git a/$BLANK_PY")"
        run_site python3 -I -X utf8 "${site%.sh}.py" "$LIST" "$LIST"
        assert_equals "$want" "$OFFENDING" "${rel%.sh}.py: strips a selector after a space or a filler, and a run a dropped space forms"
    done < <(list_sites)
    LIST="$save"
    assert_true "[ $count -ge $MIN_EXPECTED ]" "checked $count scripts (floor $MIN_EXPECTED)"
    [ "$py" = 1 ] || skip_test "python twins not checked: python3 >= 3.11 unavailable"
}

# The same rule at the other three sites, by running the code each one ships.
test_other_sites_apply_the_selector_rule() {
    local i site got want
    local label_vocab="$REPO_ROOT/bin/label-vocab-reconcile.sh"
    local tier="$REPO_ROOT/bin/regression-tier.sh"
    local ci_wait="$REPO_ROOT/plugins/workflow/scripts/ci-wait.sh"
    # shellcheck disable=SC2034 # out is read, and the rest set, by the evaluated lines
    local out cleaned='' prev strip_mb strip_vs strip_ext strip_fill strip_blank b _o _c
    eval "$(command grep '^_MD_[A-Z_]*=' "$label_vocab")"
    eval "$(command sed -n '/^md_safe() {/,/^}/p' "$label_vocab")"
    eval "$(command sed -n '/^EXCERPT_CTL=()/,/^unset _o _c/p' "$ci_wait")"
    eval "$(command sed -n '/^safe_text() {/,/^}/p' "$ci_wait")"
    # Line 4 is a selector after each space and each filler.
    local ins=("${VS_IN[@]}" "$BLANK_IN") dels=("${VS_DEL[@]}" "$BLANK_DEL") reps=("${VS_REP[@]}" "$BLANK_REP")
    for i in 0 1 2 3 4; do
        # shellcheck disable=SC2059 # the format IS the octal escape
        command printf -v out "\\357\\270\\217${ins[i]}"
        # The leading selector follows nothing, so it goes too.
        for site in md_safe safe_text regression-tier; do
            if [ "$site" = regression-tier ]; then
                strip_mb=''
                eval "$(command sed -n '/^        for b in 200/,/^        # Take the first line/p' "$tier")"
                got="$cleaned"
                # shellcheck disable=SC2059 # as above; it turns a tab into a space
                want="$(command printf "${dels[i]//\\t/ }")"
            else
                got="$("$site" "$out" | command tr -s '?')"
                # shellcheck disable=SC2059 # as above
                want="$(command printf "?${reps[i]}" | command tr -s '?')"
            fi
            assert_equals "$want" "$got" "$site: applies the selector rule (line $i)"
        done
    done
}

# The other three sites keep their own copy of the set. Build each one from the
# lines that define it and apply it to the same Cf lines, so a character added to
# the pre-scans, or to Unicode, cannot be missing there (#1807).
test_other_sites_have_the_same_cf_gap() {
    local site alts label char kept want text c
    local label_vocab="$REPO_ROOT/bin/label-vocab-reconcile.sh"
    local tier="$REPO_ROOT/bin/regression-tier.sh"
    local ci_wait="$REPO_ROOT/plugins/workflow/scripts/ci-wait.sh"
    # shellcheck disable=SC2034 # b, _o and _c are set by the evaluated lines
    local _MD_BIDI_BYTES='' strip_mb='' b _o _c EXCERPT_CTL
    if [ ! -s "$WORKDIR/cf-table.txt" ]; then
        skip_test "no Cf table: python3 >= 3.11 unavailable"
        return 0
    fi
    EXCERPT_CTL=()
    eval "$(command grep '^_MD_BIDI_BYTES=' "$label_vocab")"
    eval "$(command sed -n '/^        for b in 200/,/^        cleaned=/p' "$tier" | command sed '$d')"
    eval "$(command sed -n '/^EXCERPT_CTL=()/,/^unset _o _c/p' "$ci_wait")"
    want="$(command printf '%s\n' "${CF_KEPT[@]}" | command sort)"
    for site in label-vocab-reconcile.sh regression-tier.sh ci-wait.sh; do
        text="$(command cat "$WORKDIR/cf-0.txt" "$WORKDIR/cf-1.txt" "$WORKDIR/cf-2.txt")[$KEPT$KEPT_BASH]"
        alts=""
        case "$site" in
            label-*) alts="$_MD_BIDI_BYTES" ;;
            regression-*) alts="$strip_mb" ;;
            *) for c in "${EXCERPT_CTL[@]}"; do text="${text//"$c"/}"; done ;;
        esac
        [ -z "$alts" ] ||
            text="$(command printf '%s\n' "$text" | LC_ALL=C command sed -E "s/($alts)//g")"
        assert_contains "$text" "diff --git a/" "$site: the lines were read"
        assert_contains "$text" "[$KEPT$KEPT_BASH]" "$site: the neighbours of the set are kept"
        kept=""
        while IFS=' ' read -r label char; do
            case "$text" in *"$char"*) kept="$kept$label"$'\n' ;; esac
        done <"$WORKDIR/cf-table.txt"
        assert_equals "$want" "$(command printf '%s' "$kept" | command sort)" \
            "$site: keeps exactly the Cf characters CF_KEPT records"
    done
    # GNU sed accepts these bytes in any locale, so read the source.
    # shellcheck disable=SC2016 # the variable name is literal source text
    assert_contains "$(command grep 'sed -E -e "s/(${_MD_VS}|' "$label_vocab")" \
        "LC_ALL=C command sed" "label-vocab-reconcile.sh: the strip runs in the C locale"
}

run_test test_set_is_complete "The fixture holds the whole set"
run_test test_every_bash_site_strips_the_set "Every bash pre-scan strips every listed character"
run_test test_every_bash_site_keeps_the_other_neighbours "Every bash pre-scan keeps the neighbours python drops"
run_test test_every_bash_site_strips_rejoined_bytes "Every bash pre-scan strips a sequence its own strip forms"
run_test test_every_bash_site_handles_invalid_and_long_lines "Every bash pre-scan keeps an invalid byte's line and cuts a long one"
run_test test_every_bash_site_cuts_characters_then_strips "Every bash pre-scan cuts at 1000 characters, then strips"
run_test test_every_bash_site_strips_bytewise "Every bash pre-scan strips in the C locale"
run_test test_python_twins_print_the_same_line "Every python twin prints the same line"
run_test test_cf_gap_is_only_the_recorded_one "Bash keeps only the Cf characters recorded as visible (#1807)"
run_test test_every_site_applies_the_selector_rule "Every pre-scan and python twin strips hidden selectors (#1828) and filler runs (#1837)"
run_test test_other_sites_apply_the_selector_rule "The three other strip sites strip hidden selectors (#1828) and filler runs (#1837)"
run_test test_other_sites_have_the_same_cf_gap "The three other strip sites keep the same Cf characters (#1807)"

generate_report
