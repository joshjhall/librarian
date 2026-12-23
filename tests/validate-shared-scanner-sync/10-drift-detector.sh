# shellcheck shell=bash
# Shared-scanner drift gate: the tamper tests (#1660). Each one edits a copy of a
# synced region and proves the comparison goes red.
#
# Sourced, not executed: dispatched by tests/validate-shared-scanner-sync.sh, which
# defines the pair paths, PY_REGIONS and the extract/normalize helpers first.

# assert_tamper_detected LABEL CANONICAL DUPLICATE TAMPERED — TAMPERED (an edited
# DUPLICATE) differs from CANONICAL, and only because of the edit: the untampered
# pair must match, and the edit must have landed. Plain-bash comparison, never
# assert_true, whose eval would execute the source under test.
assert_tamper_detected() {
    local label="$1" canonical="$2" duplicate="$3" tampered="$4"
    local baseline="differs" tamper_took="no" drift="none"

    assert_not_empty "$canonical" "${label}: canonical extract is non-empty"
    assert_not_empty "$duplicate" "${label}: duplicate extract is non-empty"
    assert_not_empty "$tampered" "${label}: tampered extract is non-empty"

    [ "$canonical" = "$duplicate" ] && baseline="matches"
    assert_equals "matches" "$baseline" \
        "${label}: the untampered pair matches (tamper is the only variable)"
    [ "$duplicate" != "$tampered" ] && tamper_took="yes"
    assert_equals "yes" "$tamper_took" \
        "${label}: the tamper actually changed the region (the targeted line is present)"
    [ "$canonical" != "$tampered" ] && drift="detected"
    assert_equals "detected" "$drift" "${label}: the edit is detected as drift"
}

# The detector FIRES on drift in EACH region. A tamper on a non-JS line proves
# the extract/normalize path works beyond the first arm (#133). Comparison is in
# plain bash — NOT assert_true, which eval's its argument, and the regions hold
# shell metacharacters ($(...), quotes, |) that eval would execute.
test_detector_fires_on_drift() {
    # Region 1: debug-print-scan — tamper a Python (non-JS) evidence string.
    local dbg dbg_tampered
    dbg="$(extract_shared "$HEALTH_PATTERNS" debug-print-scan | normalize)"
    dbg_tampered="$(extract_shared "$HEALTH_PATTERNS" debug-print-scan |
        command sed 's/Debug print statement/Debug print/' | normalize)"
    assert_not_empty "$dbg_tampered" "tampered debug-print extract is non-empty (extract still works)"
    local dbg_changed="no" dbg_drift="none"
    [ "$dbg" != "$dbg_tampered" ] && dbg_changed="yes"
    [ "$dbg" != "$dbg_tampered" ] && dbg_drift="detected"
    assert_equals "yes" "$dbg_changed" "the debug-print tamper actually changed the region (non-JS 'Debug print statement' present)"
    assert_equals "detected" "$dbg_drift" "a one-line edit to the debug-print region is detected as drift"

    # Region 2: debugger-scan — tamper the Ruby arm, the one language that
    # exists ONLY in this region. A tamper on a py/js line would not prove the
    # split regions are extracted independently.
    local brk brk_tampered
    brk="$(extract_shared "$HEALTH_PATTERNS" debugger-scan | normalize)"
    brk_tampered="$(extract_shared "$HEALTH_PATTERNS" debugger-scan |
        command sed 's/Ruby debugger/Ruby dbg/' | normalize)"
    assert_not_empty "$brk_tampered" "tampered debugger extract is non-empty (extract still works)"
    local brk_changed="no" brk_drift="none"
    [ "$brk" != "$brk_tampered" ] && brk_changed="yes"
    [ "$brk" != "$brk_tampered" ] && brk_drift="detected"
    assert_equals "yes" "$brk_changed" "the debugger tamper actually changed the region ('Ruby debugger' present)"
    assert_equals "detected" "$brk_drift" "a one-line edit to the debugger region is detected as drift"

    # Region 3: is-test-file — tamper one glob arm.
    local itf itf_tampered
    itf="$(extract_shared "$HEALTH_PATTERNS" is-test-file | normalize)"
    itf_tampered="$(extract_shared "$HEALTH_PATTERNS" is-test-file |
        command sed 's/_spec\./_zzz./' | normalize)"
    assert_not_empty "$itf_tampered" "tampered is-test-file extract is non-empty"
    local itf_changed="no" itf_drift="none"
    [ "$itf" != "$itf_tampered" ] && itf_changed="yes"
    [ "$itf" != "$itf_tampered" ] && itf_drift="detected"
    assert_equals "yes" "$itf_changed" "the is-test-file tamper actually changed the region (_spec. arm present)"
    assert_equals "detected" "$itf_drift" "a one-line edit to the is-test-file region is detected as drift"

    # Region 4: yaml-list-parser (#686). Tampers the TRAILING-WHITESPACE strip,
    # not an arbitrary line — that expression is the #684 fix, and it is the one
    # place where a "harmless-looking" edit to either copy silently changes what
    # a project's declared patterns resolve to. Registering a region without a
    # tamper case would add it to SHARED_PAIRS and never prove the comparison
    # actually reaches it.
    local ylp ylp_tampered
    ylp="$(extract_shared "$HEALTH_PATTERNS" yaml-list-parser | normalize)"
    ylp_tampered="$(extract_shared "$HEALTH_PATTERNS" yaml-list-parser |
        command sed 's/item="${item%"${item##\*\[!\[:space:\]\]}"}"/item="$item"/' | normalize)"
    assert_not_empty "$ylp_tampered" "tampered yaml-list-parser extract is non-empty"
    local ylp_changed="no" ylp_drift="none"
    [ "$ylp" != "$ylp_tampered" ] && ylp_changed="yes"
    [ "$ylp" != "$ylp_tampered" ] && ylp_drift="detected"
    assert_equals "yes" "$ylp_changed" "the yaml-list-parser tamper actually changed the region (trailing-strip present)"
    assert_equals "detected" "$ylp_drift" "a one-line edit to the yaml-list-parser region is detected as drift (#686)"
}

# The detector FIRES on drift in the SECOND pair's region (#609). Deliberately
# shaped as a genuine CROSS-FILE comparison, unlike the single-file tampers
# above: the tampered text is extracted from the DUPLICATE
# (ship-issue/pre-review-gates.sh) and compared against the UNTAMPERED CANONICAL
# (loop-make-it-tested/patterns.sh). A fixture that tampered one file against
# itself would pass even if the two files were never actually paired — the
# pairing is the thing under test.
#
# The untampered-match assertion is what keeps this honest: it proves the two
# extracts are equal to begin with, so the inequality below can only come from
# the tamper. Without it, a broken extract returning empty for one side would
# make BOTH branches report "detected" and the fixture would pass vacuously.
#
# Comparison is plain bash, NOT assert_true — the region holds shell
# metacharacters ($(...), quotes, |) that assert_true's eval would execute.
test_detector_fires_on_py_region_drift() {
    local canonical duplicate tampered

    canonical="$(extract_shared "$TESTED_PATTERNS" py-public-symbols | normalize)"
    duplicate="$(extract_shared "$PRE_REVIEW_GATES" py-public-symbols | normalize)"

    assert_not_empty "$canonical" "loop-make-it-tested py-public-symbols extract is non-empty"
    assert_not_empty "$duplicate" "pre-review-gates py-public-symbols extract is non-empty"

    local baseline="differs"
    [ "$canonical" = "$duplicate" ] && baseline="matches"
    assert_equals "matches" "$baseline" "the untampered py-public-symbols pair matches (tamper is the only variable)"

    # Tamper a BEHAVIORAL line — py_symbol_is_public's `none` arm, which decides
    # whether a main()-guarded module exposes any public API at all. Prose would
    # prove less: this is the line a real one-sided bug fix would touch.
    tampered="$(extract_shared "$PRE_REVIEW_GATES" py-public-symbols |
        command sed 's/none) return 1 ;;/none) return 9 ;;/' | normalize)"
    assert_not_empty "$tampered" "tampered py-public-symbols extract is non-empty (extract still works)"

    local tamper_took="no"
    [ "$duplicate" != "$tampered" ] && tamper_took="yes"
    assert_equals "yes" "$tamper_took" "the tamper actually changed the region (the 'none) return 1' arm is present)"

    local drift="none"
    [ "$canonical" != "$tampered" ] && drift="detected"
    assert_equals "detected" "$drift" "a one-line edit to pre-review-gates' copy is detected as drift against patterns.sh"
}

# The detector FIRES on drift in the THIRD pair's regions (#695) — the
# check-decomposition <-> ship-issue/sizing LOC engine. Shaped as a genuine
# CROSS-FILE comparison like the py-public-symbols fixture above: the tamper is
# applied to the DUPLICATE (sizing.sh) and compared against the UNTAMPERED
# CANONICAL (check-decomposition/patterns.sh), because a fixture that tampered
# one file against itself would pass even if the two files were never paired.
#
# This pair is the first whose shared regions carry AWK source rather than bash.
# Nothing in extract_shared/normalize is language-aware, so that works unchanged
# — but it is exactly the kind of assumption that deserves a live fixture rather
# than a comment, which is what these tampers are.
#
# BOTH regions are tampered, on BEHAVIORAL lines:
#   loc-helpers-awk — the `is_comment` py/sh arm, which decides what counts as a
#     comment line and therefore what production LOC IS. A prose tamper would
#     prove less; this is the line a real one-sided bug fix would touch.
#   loc-measure-awk — the production subtraction itself, the single expression
#     every sizing finding in both lenses is computed from.
#
# The untampered-match assertion keeps each honest: it proves the two extracts
# are equal to begin with, so the inequality below can only come from the tamper.
# Without it a broken extract returning empty for one side would make BOTH
# branches report "detected" and the fixture would pass vacuously.
#
# Comparison is plain bash, NOT assert_true — the regions hold shell
# metacharacters that assert_true's eval would execute.
test_detector_fires_on_loc_region_drift() {
    local canonical duplicate tampered

    # --- region 1: loc-helpers-awk ------------------------------------------
    canonical="$(extract_shared "$DECOMP_PATTERNS" loc-helpers-awk | normalize)"
    duplicate="$(extract_shared "$SIZING" loc-helpers-awk | normalize)"

    # The tamper targets the `is_comment` py/sh arm — the line that decides what
    # counts as a comment and therefore what production LOC IS. Matched on the
    # distinctive `return 0` terminator of that function rather than on the arm
    # itself: the arm contains a `||`, and a sed BRE `\|` is a GNU extension that
    # BSD sed reads as a LITERAL, so an alternation-bearing pattern would silently
    # match nothing on macOS and the tamper would be a no-op there (#679 — and
    # exactly the silent class that lint catches). `s/…/…/` on a plain fixed
    # string is dialect-neutral.
    tampered="$(extract_shared "$SIZING" loc-helpers-awk |
        command sed 's/if (lang == "js" || lang == "ts" || lang == "rs" || lang == "go" || lang == "swift") return line ~/if (0) return line ~/' | normalize)"
    assert_tamper_detected "loc-helpers-awk" "$canonical" "$duplicate" "$tampered"

    # --- region 2: loc-measure-awk ------------------------------------------
    canonical="$(extract_shared "$DECOMP_PATTERNS" loc-measure-awk | normalize)"
    duplicate="$(extract_shared "$SIZING" loc-measure-awk | normalize)"

    tampered="$(extract_shared "$SIZING" loc-measure-awk |
        command sed 's/production = total - blank - comment - (tf ? 0 : test_excluded)/production = total/' | normalize)"
    assert_tamper_detected "loc-measure-awk" "$canonical" "$duplicate" "$tampered"
}

# The detector FIRES on drift in this pair's BASH-SOURCE regions (#724, #844) —
# the halves whose Python counterparts are pinned by bloat-spec-py and
# loc-tables-py. Grouped in one loop because all of them share a shape: same two
# skills, same cross-file direction, tamper differing only in the sed expression.
#
# Five regions, tampered on the things that can independently fork:
#
#   bloat-config — the NUMBERS. A drifted budget means the two lenses disagree
#                  about how big an agent definition may be.
#   int-env-sh   — the malformed-override fallback (#1652). A copy without it
#                  grades `abc` as whatever awk makes of it.
#   bloat-spec   — the ARM ORDER. `*/skills/*/*.md` sitting above
#                  `*/skills/*/SKILL.md` swallows every SKILL.md into the looser
#                  companion budget, because `case` takes the FIRST match. That
#                  is a silent misciassification, not an error, which is exactly
#                  why it needs a fixture.
#   lang-table   — the extension->LANGUAGE mapping (#844): the bash counterpart
#                  of loc_engine.EXT_LANG, whose Python copies loc-tables-py has
#                  pinned since #730 while these bash halves stayed unpinned.
#                  lint-language-table-sync.sh catches a copy that CONTRADICTS
#                  the normative table, but subset-consistency lets an extension
#                  be added to one copy only — silent there, drift here.
#   loc-attributes-awk — attr_pending's column-zero-item arm (#1511), the awk
#                  half of the loc-attributes-py tamper. A copy that kept the
#                  flag set would count the next PRODUCTION unit as test code.
#
# Tampers are FIXED STRINGS: a BRE `\|` is a GNU extension BSD sed reads as a
# literal, so an alternation-bearing pattern would match nothing on macOS and the
# tamper would be a no-op there (#679). This bites hardest on lang-table, whose
# every arm is a bracket class — hence the tamper targets the `lang="md"` VALUE,
# the one dialect-neutral fixed string on the line.
test_detector_fires_on_bash_region_drift() {
    local canonical duplicate tampered baseline tamper_took drift region sed_expr
    local canonical_file duplicate_file

    for region in int-env-sh bloat-config bloat-spec lang-table loc-attributes-awk; do
        canonical_file="$DECOMP_PATTERNS"
        duplicate_file="$SIZING"
        case "$region" in
            bloat-config)
                sed_expr='s/int_env AGENT_HIGH 400/int_env AGENT_HIGH 900/'
                ;;
            int-env-sh)
                duplicate_file="$SHIP_INT_ENV"
                sed_expr='s/sign="" value="$2" ;;/sign="" value=0 ;;/'
                ;;
            bloat-spec)
                sed_expr='s|        \*/skills/\*/SKILL.md)|        */skills/*/OTHER.md)|'
                ;;
            lang-table)
                sed_expr='s/lang="md" ;;/lang="zzz" ;;/'
                ;;
            loc-attributes-awk)
                canonical_file="$DECOMP_ATTR_AWK"
                duplicate_file="$SIZING_ATTR_AWK"
                sed_expr='s/is_attr_item(line, lang)) return 0/is_attr_item(line, lang)) return cur/'
                ;;
        esac

        canonical="$(extract_shared "$canonical_file" "$region" | normalize)"
        duplicate="$(extract_shared "$duplicate_file" "$region" | normalize)"

        assert_not_empty "$canonical" "check-decomposition ${region} extract is non-empty"
        assert_not_empty "$duplicate" "ship-issue ${region} extract is non-empty"

        baseline="differs"
        [ "$canonical" = "$duplicate" ] && baseline="matches"
        assert_equals "matches" "$baseline" \
            "the untampered ${region} pair matches (tamper is the only variable)"

        tampered="$(extract_shared "$duplicate_file" "$region" |
            command sed "$sed_expr" | normalize)"
        assert_not_empty "$tampered" "tampered ${region} extract is non-empty (extract still works)"

        tamper_took="no"
        [ "$duplicate" != "$tampered" ] && tamper_took="yes"
        assert_equals "yes" "$tamper_took" \
            "the ${region} tamper actually changed the region (the targeted line is present)"

        drift="none"
        [ "$canonical" != "$tampered" ] && drift="detected"
        assert_equals "detected" "$drift" \
            "a one-line edit to ship-issue's ${region} copy is detected as drift"
    done
}

# The detector FIRES on drift in the split-shape-awk region (#725) — the awk
# fallback half of the language split-shape table, whose Python primaries are
# covered by the split-shape-py case of the Python-primary test below.
#
# Cross-file like every other awk fixture here: the tamper is applied to the
# DUPLICATE (sizing.sh) and compared against the UNTAMPERED CANONICAL
# (check-decomposition/patterns.sh), because a fixture that tampered one file
# against itself would pass even if the two files were never paired.
#
# The tamper targets the `md` arm. Markdown is the largest and fastest-churning
# surface in this repo (#589) and the one arm whose guidance is structurally
# unlike the others — progressive disclosure rather than a module move — so a
# copy that "helpfully" rewrote it to match its siblings is the realistic drift.
#
# A fixed-string sed with no alternation: BSD sed reads BRE `\|` as a LITERAL, so
# an alternation-bearing pattern would match nothing on macOS and the tamper
# would be a silent no-op there (#679).
test_detector_fires_on_split_shape_region_drift() {
    local canonical duplicate tampered baseline tamper_took drift

    canonical="$(extract_shared "$DECOMP_PATTERNS" split-shape-awk | normalize)"
    duplicate="$(extract_shared "$SIZING" split-shape-awk | normalize)"

    assert_not_empty "$canonical" "check-decomposition split-shape-awk extract is non-empty"
    assert_not_empty "$duplicate" "sizing split-shape-awk extract is non-empty"

    baseline="differs"
    [ "$canonical" = "$duplicate" ] && baseline="matches"
    assert_equals "matches" "$baseline" \
        "the untampered split-shape-awk pair matches (tamper is the only variable)"

    tampered="$(extract_shared "$SIZING" split-shape-awk |
        command sed 's/return "progressive disclosure/return "zzz disclosure/' | normalize)"
    assert_not_empty "$tampered" "tampered split-shape-awk extract is non-empty (extract still works)"

    tamper_took="no"
    [ "$duplicate" != "$tampered" ] && tamper_took="yes"
    assert_equals "yes" "$tamper_took" \
        "the tamper actually changed the region (the md progressive-disclosure arm is present)"

    drift="none"
    [ "$canonical" != "$tampered" ] && drift="detected"
    assert_equals "detected" "$drift" \
        "a one-line edit to sizing.sh's split-shape copy is detected as drift (#725)"
}

# The detector FIRES on drift in the unit-segmenter pair — sizing.sh's proposal
# side vs split-verify.sh's verification side (#695). This pair is a NESTED
# region: `unit-segmenters-awk` sits inside `loc-helpers-awk`, which is itself
# shared with check-decomposition. That nesting is why extract_shared drops every
# sentinel line rather than only its own region's, and this fixture is what
# proves the inner region is still extracted independently rather than being
# swallowed by the outer one.
#
# It matters beyond bookkeeping: sizing.sh decides a file should be split and
# split-verify.sh decides whether the split lost anything. If their segmenters
# disagree about what a unit IS, the verifier can bless a split that dropped a
# function the sizer counted — silently, and only on the bash fallback path.
#
# Tampered on the `sh` arm of is_unit_header: split-verify's own suite is shell,
# so that arm is the one a careless edit is most likely to touch.
test_detector_fires_on_segmenter_region_drift() {
    local canonical duplicate tampered baseline tamper_took drift

    canonical="$(extract_shared "$SIZING" unit-segmenters-awk | normalize)"
    duplicate="$(extract_shared "$SPLIT_VERIFY" unit-segmenters-awk | normalize)"

    assert_not_empty "$canonical" "sizing unit-segmenters-awk extract is non-empty"
    assert_not_empty "$duplicate" "split-verify unit-segmenters-awk extract is non-empty"

    baseline="differs"
    [ "$canonical" = "$duplicate" ] && baseline="matches"
    assert_equals "matches" "$baseline" "the untampered unit-segmenters-awk pair matches (tamper is the only variable)"

    tampered="$(extract_shared "$SPLIT_VERIFY" unit-segmenters-awk |
        command sed 's/if (lang == "sh") return line ~/if (0) return line ~/' | normalize)"
    assert_not_empty "$tampered" "tampered unit-segmenters-awk extract is non-empty (extract still works)"

    tamper_took="no"
    [ "$duplicate" != "$tampered" ] && tamper_took="yes"
    assert_equals "yes" "$tamper_took" "the tamper actually changed the region (the sh arm is present)"

    drift="none"
    [ "$canonical" != "$tampered" ] && drift="detected"
    assert_equals "detected" "$drift" "a one-line edit to split-verify's segmenter copy is detected as drift"

    # THIRD holder (#727): check-decomposition/patterns.sh carries this region
    # too. Until #727 its copy was inside loc-helpers-awk but bore no inner
    # sentinels, so patterns.sh <-> split-verify.sh was pinned only TRANSITIVELY
    # through sizing.sh. That was enough while the segmenters were static; the
    # rs/go arms are now the most-edited lines in the file, and a three-way
    # region where one leg is unpinned is how two of three copies drift.
    #
    # Tampered on the `go` receiver arm — the rule #727 added, and the one a
    # careless edit is most likely to touch. Matched on the distinctive
    # `^func[ \t]*\(` opener via a fixed string: the arm contains `||`, and a
    # sed BRE `\|` is a GNU extension BSD sed reads as a LITERAL (#679), so an
    # alternation-bearing pattern would silently no-op on macOS.
    canonical="$(extract_shared "$DECOMP_PATTERNS" unit-segmenters-awk | normalize)"
    assert_not_empty "$canonical" "check-decomposition unit-segmenters-awk extract is non-empty"

    baseline="differs"
    [ "$canonical" = "$duplicate" ] && baseline="matches"
    assert_equals "matches" "$baseline" "patterns.sh's segmenter copy matches split-verify's (three-way region)"

    tampered="$(extract_shared "$SPLIT_VERIFY" unit-segmenters-awk |
        command sed 's|if (lang == "go") return line ~ /\^func\[ .t\]\*|if (0) return line ~ /^func[ \\t]*|' | normalize)"
    assert_not_empty "$tampered" "tampered go-arm extract is non-empty (extract still works)"

    tamper_took="no"
    [ "$duplicate" != "$tampered" ] && tamper_took="yes"
    assert_equals "yes" "$tamper_took" "the tamper actually changed the region (the go receiver arm is present)"

    drift="none"
    [ "$canonical" != "$tampered" ] && drift="detected"
    assert_equals "detected" "$drift" "a one-line edit to the go receiver arm is detected against patterns.sh"
}

# The detector FIRES on drift in EACH region of the FOURTH pair — the Python
# primaries (#730). Same cross-file shape as the awk fixtures above: the tamper
# is applied to the DUPLICATE (sizing.py) and compared against the UNTAMPERED
# CANONICAL (check-decomposition/patterns.py), because a fixture that tampered
# one file against itself would pass even if the two were never paired.
#
# Every tamper targets a BEHAVIORAL line, one per region, chosen as the line a
# real one-sided bug fix would touch:
#
#   loc-tables-py   — the `md` entry of NEST_UNIT. Markdown's indent unit is 2
#                     where almost everything else is 4, so a copy that "tidied"
#                     it to 4 would change max-nesting in every markdown metrics
#                     string while looking like a consistency cleanup.
#   loc-helpers-py  — _int_env's ValueError fallback. This is what makes a
#                     malformed threshold env var fall back to the default
#                     instead of crashing the scan; a copy that dropped it would
#                     fail only on malformed input, i.e. rarely and loudly.
#   loc-unit-py     — md_slug's slugging arm. THE #730 fork: sizing.py used to
#                     hardcode "section" here while patterns.py slugged the
#                     heading text.
#   loc-measure-py  — the production subtraction, the single expression every
#                     sizing finding in BOTH lenses is computed from.
#
# Each is a fixed-string sed with no alternation: BSD sed reads BRE `\|` as a
# LITERAL, so an alternation-bearing pattern would match nothing on macOS and the
# tamper would be a silent no-op there (#679).
#
# The untampered-match assertion per region is what keeps each honest — it proves
# the two extracts are equal to begin with, so the inequality can only come from
# the tamper. Without it a broken extract returning empty for one side would make
# BOTH branches report "detected" and the fixture would pass vacuously.
#
# Each region is then tampered a second time by INDENTATION ALONE (#1619): one
# level is stripped from every line. The trimmed texts must stay equal, which
# proves the only difference left for the detector to see is leading whitespace.
test_detector_fires_on_python_primary_drift() {
    local region canonical duplicate tampered dedented sed_expr

    for region in $PY_REGIONS; do
        case "$region" in
            loc-tables-py)
                # NEST_UNIT's `md` entry. Was `s/"md": 2}/"md": 4}/` back when
                # the dict fit on one line; adding `swift` (#728) pushed it to
                # one-key-per-line, so the closing brace is no longer on it.
                # Anchored on the trailing comma instead, which is still a fixed
                # string and still unique in the region (EXT_LANG's md entry is
                # `"md": "md",`, a different value).
                sed_expr='s/    "md": 2,/    "md": 4,/'
                ;;
            loc-helpers-py)
                sed_expr='s/        return default/        return 0/'
                ;;
            loc-unit-py)
                sed_expr='s/            out.append(ch)/            out.append("x")/'
                ;;
            loc-measure-py)
                # Retargeted by #851: the subtraction is now CONDITIONAL on
                # test_file, so the old literal no longer exists and the tamper
                # would silently stop taking — a drift check that is green and
                # vacuous, which is the failure this suite exists to prevent.
                sed_expr='s/    production = total - blank - comment - (0 if test_file else test_excluded)/    production = total/'
                ;;
            bloat-spec-py)
                # Targets the AGENT budget — the arm #724's headline fixture
                # lands on. A drifted copy here means the two lenses disagree
                # about how big an agent definition may be, which is the class
                # of fork this region exists to make impossible.
                sed_expr='s/            _int_env("AGENT_HIGH", 400),/            _int_env("AGENT_HIGH", 900),/'
                ;;
            split-shape-py)
                # Targets the `sh` ARM, not the fallback: shell is this repo's
                # own largest scanner surface, so a drifted shell shape is the
                # one that would misdirect a reader here first. A drift means
                # the audit backlog and the per-PR review propose DIFFERENT
                # destinations for the same file — advice that contradicts
                # itself across lenses, which is the whole fork #725 closes.
                sed_expr='s/    "sh": "sourced fragment/    "sh": "zzz fragment/'
                ;;
            bundle-seam-py)
                # Targets the CONCEPT row's anti-orphan clause (#729) — the one
                # sentence in this region whose loss is silent and permanent. A
                # drifted copy means one lens tells the reader to add the index
                # line and the other does not; following the lens that does not
                # produces #697 exactly: the lesson on disk, absent from the
                # index, never recalled, nothing erroring.
                sed_expr='s/                "line (an extracted concept with no index line is an orphan)"/                "line (optional)"/'
                ;;
            loc-attributes-py)
                # Targets attr_pending's column-zero-item arm (#1511). A copy
                # that kept the flag set would mark the next PRODUCTION unit as
                # test code, so the two lenses would count one file differently.
                sed_expr='s/        return False/        return pending/'
                ;;
            *)
                _fail "no tamper case for region ${region}" \
                    "Every region in PY_REGIONS needs a tamper, or its registration is unproven."
                continue
                ;;
        esac

        canonical="$(region_text "$DECOMP_PATTERNS_PY" "$region")"
        duplicate="$(region_text "$SIZING_PY" "$region")"

        tampered="$(extract_shared_multi "$SIZING_PY" "$region" |
            command sed "$sed_expr" | normalize_py)"
        assert_tamper_detected "$region" "$canonical" "$duplicate" "$tampered"

        dedented="$(extract_shared_multi "$SIZING_PY" "$region" |
            command sed 's/^    //' | normalize_py)"
        assert_equals "$(normalize <<<"$duplicate")" "$(normalize <<<"$dedented")" \
            "${region}: the dedent tamper changes indentation and nothing else"
        assert_tamper_detected "${region} (indentation only)" \
            "$canonical" "$duplicate" "$dedented"
    done
}

# The detector FIRES when exactly ONE constituent file of a multi-file member
# drifts (#772 AC2).
#
# This is the property the multi-file support exists to preserve, and it is NOT
# implied by the per-region fixture above. That one tampers whichever file
# happens to hold the region; this one pins the harder direction — the tampered
# file is the SECOND of the member's list, and the first is left untouched. A
# reassembly bug that only ever read the first file would leave the region
# EMPTY, `assert_not_empty` would fail loudly, and the drift assertion would
# never be reached. A bug that read the files but dropped the second's lines
# would compare two truncated regions as equal and pass silently — which is the
# failure mode the issue names, and the one this fixture is aimed at.
#
# Shaped as a genuine CROSS-FILE comparison like every other fixture here: the
# tamper is applied to the DUPLICATE member (ship-issue) and compared against
# the UNTAMPERED CANONICAL (check-decomposition).
#
# The untampered-match assertion keeps it honest: it proves the two members
# reassemble equal to begin with, so the inequality below can only come from the
# tamper. Without it a broken extract returning empty for one side would make
# BOTH branches report "detected" and the fixture would pass vacuously.
test_detector_fires_on_multifile_member_drift() {
    local canonical duplicate tampered
    local first_file second_file untouched_before untouched_after

    # bundle-seam-py lives in prose_spec.py — the SECOND file of the member.
    first_file="$(split_member "$SIZING_PY" | command head -1)"
    second_file="$(split_member "$SIZING_PY" | command sed -n '2p')"
    assert_not_empty "$first_file" "the duplicate member has a first file"
    assert_not_empty "$second_file" "the duplicate member has a second file (it is genuinely multi-file)"

    canonical="$(region_text "$DECOMP_PATTERNS_PY" bundle-seam-py)"
    duplicate="$(region_text "$SIZING_PY" bundle-seam-py)"

    # The region really does live in the SECOND file, not the first. Without
    # this the fixture could be tampering the first file and proving nothing
    # about reassembly reaching past it.
    untouched_before="$(extract_shared "$first_file" bundle-seam-py)"
    assert_equals "" "$untouched_before" \
        "bundle-seam-py is absent from the member's FIRST file (the tamper lands in the second)"

    # Tamper the CONCEPT row's anti-orphan clause, same behavioral line the
    # per-region fixture targets — a fixed string, since BSD sed reads a BRE
    # `\|` as a literal (#679).
    tampered="$(extract_shared_multi "$SIZING_PY" bundle-seam-py |
        command sed 's/                "line (an extracted concept with no index line is an orphan)"/                "line (optional)"/' | normalize_py)"
    assert_tamper_detected "bundle-seam-py in ONE file of a multi-file member (#772)" \
        "$canonical" "$duplicate" "$tampered"

    # The member's OTHER file is untouched by the tamper — this fixture mutates
    # exactly one constituent, which is what AC2 asks for.
    untouched_after="$(extract_shared "$first_file" loc-tables-py | normalize)"
    assert_not_empty "$untouched_after" \
        "the member's first file still yields its own region (only one constituent was tampered)"
}
