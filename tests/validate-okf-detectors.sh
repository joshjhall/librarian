#!/usr/bin/env bash
# check-okf-conformance detector behavioral gate (issue #668).
#
# check-okf-conformance validates a memory bundle against the OKF v0.2 SCHEMA
# FLOOR (§11): parseable frontmatter, a non-empty `type`, and reserved files
# (`index.md`, `log.md`) following §8/§9. Like every scanner in this family, its
# bash<->python parity is covered by tests/validate-python-ports.sh and
# tests/validate-prescan-differential.sh — neither of which can catch a
# regression where BOTH impls break the same way (#684). This gate is the
# behavioral half: purpose-built fixtures driven through the scanner, asserting
# the SPECIFIC category each must emit and — just as importantly — that the
# permissive cases stay SILENT.
#
# THE CENTRAL PROPERTY THIS GATE EXISTS TO PIN is the split between two kinds of
# failure, which the motivating epic (#664) says is how this lands wrong when
# conflated:
#
#   * THE BUNDLE is never rejected. Unknown `type` values, unrecognized extra
#     keys, a missing okf_version, an absent index.md, and version DRIFT are all
#     findings-or-silence at EXIT 0 (§11, §12). test_permissive_conformance and
#     test_version_drift own this.
#   * THE TOOL fails loud. An unresolvable/malformed version pin, a usage error,
#     and a missing file list exit NON-ZERO with an actionable message
#     (#538/#571). test_fail_loud_runtime owns this, with separate fixtures from
#     the permissive side so neither can drift into the other.
#
# The HEALTHY-BUNDLE fixture (test_healthy_bundle_is_silent) is the guard against
# the classic failure of a validator like this: a detector that fires on
# everything still passes every positive fixture. A conformant bundle exercising
# every file kind must produce EXACTLY ZERO rows.
#
# Each category is asserted against BOTH the Python primary (patterns.py) and the
# bash fallback (PATTERNS_FORCE_BASH=1 patterns.sh) — free parity reinforcement on
# top of validate-python-ports.sh's whole-corpus diff.
#
# The port reads only file CONTENT plus the bundle-root env vars, so its CWD is
# irrelevant and every fixture runs from $WORKDIR with absolute paths.
#
# SKIPS (does not fail) the python assertions when a python3>=3.11 is unavailable
# — the same posture as validate-lifecycle-detectors.sh; the bash path is still
# asserted.
#
# Pure bash-3.2 + coreutils; full /usr/bin/* paths per project convention.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS_DIR="$REPO_ROOT/plugins/review-audit/skills"

REAL_BASH="$(command -v bash)"

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"

test_suite "check-okf-conformance detector fixtures (#668)"

HAVE_PY=0
if command -v python3 >/dev/null 2>&1 &&
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    HAVE_PY=1
fi

# PHYSICAL path: macOS $TMPDIR is under /var, a symlink to /private/var, so
# `mktemp -d` returns /var/... while git and realpath-based code resolve the
# same dir to /private/var/... Any prefix match between the two spellings
# fails, silently dropping rows or refusing valid paths (#932).
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT

SK="$SKILLS_DIR/check-okf-conformance"

# The bundle root every fixture uses. Set explicitly rather than relying on the
# default so a fixture's absolute /tmp path is still "inside the bundle": the
# root matcher accepts a root nested anywhere in the path (`*/ROOT/*`), which is
# what makes an out-of-tree fixture testable at all.
FIXTURE_ROOT=".claude/memory"

# --- Scanner drivers ---------------------------------------------------------
# run_impl IMPL LIST — every row one impl emits. IMPL is "py" or "sh".
# Env overrides are passed through from the caller's environment.
run_impl() {
    local impl="$1" list="$2"
    if [ "$impl" = py ]; then
        python3 "$SK/patterns.py" "$list" 2>/dev/null
    else
        /usr/bin/env PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null
    fi
}

# emit_rows IMPL LIST CAT — the rows one impl emits for a single category.
emit_rows() {
    local impl="$1" list="$2" cat="$3"
    OKF_BUNDLE_ROOT="${OKF_BUNDLE_ROOT-$FIXTURE_ROOT}" run_impl "$impl" "$list" |
        command awk -F '\t' -v c="$cat" '$3 == c'
}

# assert_fires LIST CAT NEEDLE MSG — the category fires (rows contain NEEDLE) in
# BOTH impls. Python side skipped (not failed) when absent.
assert_fires() {
    local list="$1" cat="$2" needle="$3" msg="$4"
    assert_contains "$(emit_rows sh "$list" "$cat")" "$needle" "$msg (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains "$(emit_rows py "$list" "$cat")" "$needle" "$msg (python)"
    fi
}

# assert_silent LIST CAT MSG — the category emits NOTHING in both impls.
assert_silent() {
    local list="$1" cat="$2" msg="$3"
    assert_output_empty "$(emit_rows sh "$list" "$cat")" "$msg (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_output_empty "$(emit_rows py "$list" "$cat")" "$msg (python)"
    fi
}

# assert_no_rows LIST MSG — the scanner emits NOTHING AT ALL in both impls.
# Stronger than assert_silent (which is per-category) and the shape the
# healthy-bundle fixture needs.
assert_no_rows() {
    local list="$1" msg="$2"
    assert_output_empty \
        "$(OKF_BUNDLE_ROOT="${OKF_BUNDLE_ROOT-$FIXTURE_ROOT}" run_impl sh "$list")" \
        "$msg (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="${OKF_BUNDLE_ROOT-$FIXTURE_ROOT}" run_impl py "$list")" \
            "$msg (python)"
    fi
}

# fresh_bundle — a unique scratch bundle root per fixture; echoes the bundle dir
# (i.e. <scratch>/.claude/memory), so a caller writes concepts straight into it.
fresh_bundle() {
    local d
    d="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command mkdir -p "$d/$FIXTURE_ROOT"
    command printf '%s' "$d/$FIXTURE_ROOT"
}

# make_list OUTFILE PATH... — write a newline file list, echo its path.
make_list() {
    local out="$1"
    shift
    : >"$out"
    local p
    for p in "$@"; do
        command printf '%s\n' "$p" >>"$out"
    done
    command printf '%s' "$out"
}

# list_bundle BUNDLE — a file list of every *.md in BUNDLE, sorted.
list_bundle() {
    local b="$1" out="$1/../../../list.txt"
    command find "$b" -name '*.md' 2>/dev/null | command sort >"$out"
    command printf '%s' "$out"
}

# ============================================================================
# HEALTHY BUNDLE — zero findings.
#
# The guard against a detector that fires on everything: a validator whose rules
# are all slightly too eager still passes every positive fixture below, and only
# this case catches it. Deliberately exercises EVERY file kind the scanner routes
# — root index.md with a matching okf_version, root log.md, a bundle-root
# concept, a NESTED concept, and a nested index.md with no frontmatter — so a
# rule that over-fires on any one of them shows up here.
# ============================================================================
test_healthy_bundle_is_silent() {
    local b list
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"

    # Root index.md: frontmatter permitted, carrying ONLY okf_version (§8/§12),
    # and matching the pin so there is no drift.
    #
    # The index NAMES THE REAL ROOT CONCEPTS (#669). It used to point at a lone
    # `a.md` that the fixture never created — invisible while the scanner was
    # per-file, but a genuine `memory-dangling-index` once slice B reads the
    # bundle as a graph, and it left both root concepts orphaned besides. A
    # bundle this fixture calls "fully conformant" must now also be structurally
    # healthy, or it cannot serve as the zero-rows baseline for either pass.
    command printf -- '---\nokf_version: "0.2"\n---\n\n# Index\n\n* [Minimal](minimal.md) - a thing\n* [Rich](rich.md) - another thing\n' >"$b/index.md"
    # Root log.md with a conformant ISO date heading (§9).
    command printf -- '# Log\n\n## 2026-08-19\n* **Update**: a thing\n' >"$b/log.md"
    # A minimal concept: `type` alone is FULLY conformant (§4.1) — the floor and
    # nothing more.
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/minimal.md"
    # A rich concept: recommended keys, a nested mapping, and a list value.
    command printf -- '---\ntype: Reference\ntitle: A thing\ndescription: one line\ntags: [a, b]\nmetadata:\n  status: stable\n---\n\nBody.\n' >"$b/rich.md"
    # A NESTED concept, and a nested index.md with NO frontmatter (the normal
    # conformant shape for a non-root index).
    #
    # IT CARRIES THE SECTIONS ITS TYPE REQUIRES. `project` is one of the two
    # types with a `body_requirements` entry (**Why:** | **How to apply:**), so
    # a bare "Nested body." is NOT conformant — this fixture asserted zero rows
    # only because the health pass walked the root and never descended. Once it
    # does, the row it emits here is a TRUE positive, and the fixture was the
    # thing that was wrong: a bundle this case calls "fully conformant" has to
    # actually be conformant, or it cannot serve as the zero-rows baseline.
    command printf -- '---\ntype: project\n---\n\n**Why:** nested concepts are health-checked too.\n\n**How to apply:** give a required section to every type that declares one.\n' >"$b/sub/nested.md"
    command printf -- '# Sub index\n\n* [Nested](nested.md) - a nested thing\n' >"$b/sub/index.md"

    list="$(list_bundle "$b")"
    assert_no_rows "$list" "okf: a fully conformant bundle produces ZERO findings"
}

# ============================================================================
# okf-missing-type — `type` is the sole always-required key (§4.1)
# ============================================================================
test_missing_type() {
    local b list

    # No `type` key at all, despite other keys being present.
    b="$(fresh_bundle)"
    command printf -- '---\ndescription: has everything but type\ntitle: A\n---\n\nBody.\n' >"$b/no-type.md"
    list="$(make_list "$b/../../../l" "$b/no-type.md")"
    assert_fires "$list" okf-missing-type "Concept frontmatter has no type key" \
        "okf: a concept with no type key fires"

    # Present but EMPTY — asserted separately from absent, because they are
    # different branches with different evidence labels and a regression can
    # break one while the other still fires.
    b="$(fresh_bundle)"
    command printf -- '---\ntype:\n---\n\nBody.\n' >"$b/empty-type.md"
    list="$(make_list "$b/../../../l" "$b/empty-type.md")"
    assert_fires "$list" okf-missing-type "Concept type is present but empty" \
        "okf: a concept with an empty type fires"

    # Whitespace-only is also empty.
    b="$(fresh_bundle)"
    command printf -- '---\ntype:   \n---\n\nBody.\n' >"$b/ws-type.md"
    list="$(make_list "$b/../../../l" "$b/ws-type.md")"
    assert_fires "$list" okf-missing-type "Concept type is present but empty" \
        "okf: a whitespace-only type fires"
}

# ============================================================================
# okf-unparseable-frontmatter — §11 item 1
# ============================================================================
test_unparseable_frontmatter() {
    local b list

    # No frontmatter block at all.
    b="$(fresh_bundle)"
    command printf -- 'Just a body, no frontmatter.\n' >"$b/bare.md"
    list="$(make_list "$b/../../../l" "$b/bare.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Concept has no frontmatter block" \
        "okf: a concept with no frontmatter block fires"

    # An opening delimiter that is never closed.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n' >"$b/unterminated.md"
    list="$(make_list "$b/../../../l" "$b/unterminated.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter block is not terminated" \
        "okf: an unterminated frontmatter block fires"

    # A line inside the block that is neither a key, a list item, a comment, nor
    # indented continuation.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\nTHIS LINE HAS NO COLON\n---\n\nBody.\n' >"$b/badline.md"
    list="$(make_list "$b/../../../l" "$b/badline.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter line is not parseable" \
        "okf: an unparseable frontmatter line fires"

    # An empty file has no block either.
    b="$(fresh_bundle)"
    : >"$b/empty.md"
    list="$(make_list "$b/../../../l" "$b/empty.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Concept has no frontmatter block" \
        "okf: an empty concept file fires"

    # scan_index has its OWN parse_frontmatter call and its OWN unparseable
    # emit, reached only when an index.md OPENS a block (first line `---`) that
    # then fails to parse. Every fixture above routes through scan_concept, so
    # without these two the index-side error path is unexecuted in both impls —
    # including whether the bad-line LINE NUMBER is reported correctly there.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter block is not terminated" \
        "okf: an index.md with an unterminated block fires via scan_index"

    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\nTHIS LINE HAS NO COLON\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-unparseable-frontmatter "Frontmatter line is not parseable" \
        "okf: an index.md with a bad interior line fires via scan_index"
    # ...at the offending line (3), not at line 1 — the index path passes
    # FM_ERR_LINE through just as the concept path does.
    assert_contains "$(emit_rows sh "$list" okf-unparseable-frontmatter)" "	3	" \
        "okf: the index.md bad-line finding points at the offending line (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains "$(emit_rows py "$list" okf-unparseable-frontmatter)" "	3	" \
            "okf: the index.md bad-line finding points at the offending line (python)"
    fi

    # An unparseable index.md reports ONLY the parse error — the structure and
    # drift rules downstream of the parse must not also fire on a block that
    # could not be read.
    assert_silent "$list" okf-reserved-file-structure \
        "okf: an unparseable index.md does not also emit a structure finding"
    assert_silent "$list" okf-version-drift \
        "okf: an unparseable index.md does not also emit a drift finding"

    # NEGATIVE: comments, list items, and nested mappings inside the block are
    # all parseable and must NOT fire. Without this, tightening the grammar to
    # "keys only" would pass every positive case above.
    b="$(fresh_bundle)"
    command printf -- '---\n# a comment\ntype: user\ntags:\n  - one\n  - two\nnested:\n  key: value\n---\n\nBody.\n' >"$b/rich.md"
    list="$(make_list "$b/../../../l" "$b/rich.md")"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: comments, list items and nested mappings are parseable (silent)"
}

# ============================================================================
# okf-reserved-file-structure — §8 (index.md) and §9 (log.md)
# ============================================================================
test_reserved_file_structure() {
    local b list

    # §8: a NON-ROOT index.md may carry no frontmatter at all.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\ntitle: Not allowed here\n---\n\n# Sub index\n' >"$b/sub/index.md"
    list="$(make_list "$b/../../../l" "$b/sub/index.md")"
    assert_fires "$list" okf-reserved-file-structure "index.md carries frontmatter" \
        "okf: a nested index.md with frontmatter fires"

    # §8: a ROOT index.md may carry okf_version — but NOTHING ELSE.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\ntitle: Also not allowed\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-reserved-file-structure "index.md carries frontmatter" \
        "okf: a root index.md with keys beyond okf_version fires"

    # ROOT-vs-NESTED, isolated. The two cases above both carry a key OTHER than
    # okf_version, so they fire through the "extra keys" arm and would still fire
    # if the root/nested distinction were erased entirely. This fixture is the
    # one that isolates it: a NESTED index.md carrying ONLY okf_version. §8
    # permits that key at the bundle ROOT alone, so it must fire here — and a
    # mutation making every index look like the root leaves it silent.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\nokf_version: "0.2"\n---\n\n# Sub index\n' >"$b/sub/index.md"
    list="$(make_list "$b/../../../l" "$b/sub/index.md")"
    assert_fires "$list" okf-reserved-file-structure "index.md carries frontmatter" \
        "okf: a NESTED index.md carrying only okf_version still fires (§8 is root-only)"

    # ...and that nested declaration is NOT a drift signal even when it differs
    # from the pin: §12 scopes okf_version to the bundle-root index.md, so a
    # nested one is a structure problem, not a version statement.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\nokf_version: "9.9"\n---\n\n# Sub index\n' >"$b/sub/index.md"
    list="$(make_list "$b/../../../l" "$b/sub/index.md")"
    assert_silent "$list" okf-version-drift \
        "okf: a nested index.md okf_version is not read as a bundle version declaration"

    # §9: a non-ISO date heading in a log.md.
    b="$(fresh_bundle)"
    command printf -- '# Log\n\n## March 2026\n* **Update**: a thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    assert_fires "$list" okf-reserved-file-structure "log.md date heading is not ISO 8601" \
        "okf: a non-ISO log.md date heading fires"

    # NEGATIVE: a conformant ISO heading stays silent.
    b="$(fresh_bundle)"
    command printf -- '# Log\n\n## 2026-08-19\n* **Update**: a thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    assert_silent "$list" okf-reserved-file-structure \
        "okf: an ISO 8601 log.md date heading is silent"

    # NEGATIVE: a date-shaped heading inside a FENCED block is example text, not
    # a heading, and must not fire.
    b="$(fresh_bundle)"
    command printf -- '# Log\n\n```\n## Not-A-Date\n```\n\n## 2026-08-19\n* thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    assert_silent "$list" okf-reserved-file-structure \
        "okf: a heading inside a fenced block is not a log date heading"

    # The reserved files are EXEMPT from concept-level rules. Neither carries a
    # `type`, and neither may be reported for lacking one — this is the §3.1
    # routing, and a regression that treated reserved files as concepts would
    # light up every bundle in existence.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [A](a.md) - thing\n' >"$b/index.md"
    command printf -- '# Log\n\n## 2026-08-19\n* thing\n' >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/index.md" "$b/log.md")"
    assert_silent "$list" okf-missing-type \
        "okf: index.md and log.md are exempt from the required-type rule"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: index.md and log.md are exempt from the frontmatter rule"
}

# ============================================================================
# okf-version-drift — LOW, and EXIT 0 (§12)
# ============================================================================
test_version_drift() {
    local b list rc out

    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "9.9"\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_fires "$list" okf-version-drift "Bundle declares okf_version 9.9" \
        "okf: a declared version differing from the pin fires"

    # The row is LOW — drift is worth surfacing, never worth failing over.
    assert_contains "$(emit_rows sh "$list" okf-version-drift)" "LOW" \
        "okf: version drift is emitted at LOW certainty (bash)"

    # ...AND THE SCAN EXITS 0. This is the acceptance criterion in the issue and
    # the §12 "best-effort consumption rather than refusing" rule. Asserted on
    # the exit STATUS, not just the row, because a rule that emitted the finding
    # and then exited non-zero would satisfy every assertion above.
    rc=0
    out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" /usr/bin/env PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" || rc=$?
    assert_exit 0 "$rc" "okf: version drift exits 0, it does not reject the bundle (bash)"
    assert_contains "$out" "okf-version-drift" "okf: the drift row is present on that exit-0 run (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc=0
        out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" python3 "$SK/patterns.py" "$list" 2>/dev/null)" || rc=$?
        assert_exit 0 "$rc" "okf: version drift exits 0, it does not reject the bundle (python)"
        assert_contains "$out" "okf-version-drift" "okf: the drift row is present on that exit-0 run (python)"
    fi

    # A MATCHING version is silent.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: "0.2"\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_silent "$list" okf-version-drift \
        "okf: a declared version matching the pin is silent"

    # An UNQUOTED declaration is the same value — the unquote step must not make
    # `0.2` and `"0.2"` disagree.
    b="$(fresh_bundle)"
    command printf -- '---\nokf_version: 0.2\n---\n\n# Index\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_silent "$list" okf-version-drift \
        "okf: an unquoted matching okf_version is silent"

    # The PIN IS READ FROM ONE PLACE. Overriding it flips the verdict on the SAME
    # fixture: what was conformant becomes drift. This is what proves no impl
    # carries a hardcoded version of its own — a literal "0.2" buried in the
    # detector would keep this fixture silent.
    assert_contains \
        "$(OKF_PINNED_VERSION="1.0" emit_rows sh "$list" okf-version-drift)" \
        "pinned 1.0" \
        "okf: the pin is read from ONE source — overriding it flips the same fixture to drift (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains \
            "$(OKF_PINNED_VERSION="1.0" emit_rows py "$list" okf-version-drift)" \
            "pinned 1.0" \
            "okf: the pin is read from ONE source — overriding it flips the same fixture to drift (python)"
    fi
}

# ============================================================================
# PERMISSIVE CONFORMANCE (§11) — the MUST-NOTs.
#
# Each of these is a thing the spec explicitly forbids rejecting a bundle for.
# They are the reason this scanner is a reporter and not a gate, and each gets
# its own fixture so a regression cannot take out one while the others hold.
# ============================================================================
test_permissive_conformance() {
    local b list

    # §4.1: an UNKNOWN type value is fully conformant. Consumers MUST tolerate
    # unknown types — there is no registry to check against.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: Some Entirely Invented Type\n---\n\nBody.\n' >"$b/unknown.md"
    list="$(make_list "$b/../../../l" "$b/unknown.md")"
    assert_no_rows "$list" "okf: an unknown type value is conformant (no rows at all)"

    # §4.1 Extensions: unrecognized extra keys MUST NOT cause rejection — and a
    # `stale_check`-style LOCAL EXTENSION specifically, which is this repo's own
    # (#631) and exactly the kind of producer-defined key a portable validator
    # must not flag.
    b="$(fresh_bundle)"
    # `type: reference`, not `feedback`: this case is about EXTRA KEYS being
    # tolerated, and the type is incidental to that. `feedback` carries a
    # configured body requirement (#669), so using it here would drag an
    # unrelated health rule into a conformance assertion and make the fixture
    # test two things at once. The body-requirement rule gets its own fixture in
    # test_memory_missing_why, where a missing **Why:** is the point.
    command printf -- '---\ntype: reference\nstale_after: 2026-10-31\nstale_check: "what specifically rots"\nwholly_invented_key: 42\n---\n\nBody.\n' >"$b/ext.md"
    list="$(make_list "$b/../../../l" "$b/ext.md")"
    # OKF_TODAY pinned BEFORE stale_after: unpinned, this case read the real
    # clock and began firing memory-stale on 2026-10-31 — a staleness row in a
    # case about extra keys. Staleness itself is pinned by test_memory_stale.
    OKF_TODAY=2026-01-01 assert_no_rows "$list" "okf: unrecognized extra keys incl. a stale_check extension are conformant"

    # §11/§12: a bundle-root index.md with NO okf_version is fine — declaring one
    # is optional.
    b="$(fresh_bundle)"
    # The index names a concept that EXISTS. Pointing at an absent `a.md` was
    # invisible to the per-file passes but is a real `memory-dangling-index`
    # under slice B (#669) — and it has nothing to do with okf_version, which is
    # what this case is about.
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/thing.md"
    command printf -- '# Index\n\n* [A](thing.md) - thing\n' >"$b/index.md"
    list="$(make_list "$b/../../../l" "$b/index.md")"
    assert_no_rows "$list" "okf: a root index.md without okf_version is conformant"

    # §11: a MISSING index.md is not a finding. A bundle of concepts alone, with
    # no index at all, is conformant.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/lonely.md"
    list="$(make_list "$b/../../../l" "$b/lonely.md")"
    assert_no_rows "$list" "okf: a bundle with no index.md at all is conformant"

    # §11: BROKEN CROSS-LINKS must not be rejected. A link to a file that does
    # not exist is explicitly on the MUST-NOT list; the graph slice (#669) is
    # where link health lives, not here.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n---\n\nSee [gone](does-not-exist.md) and [[missing-wikilink]].\n' >"$b/links.md"
    list="$(make_list "$b/../../../l" "$b/links.md")"
    assert_no_rows "$list" "okf: broken cross-links are not a conformance finding"
}

# ============================================================================
# BUNDLE DISCOVERY — root override, normalization, and no-bundle exit 0
# ============================================================================
test_bundle_discovery() {
    local b list d rc out alt

    # A repo with NO bundle exits 0 and reports nothing. The file list is a real
    # markdown file that simply is not under any bundle root.
    d="$(command mktemp -d "$WORKDIR/case.XXXXXX")"
    command printf -- 'Not a bundle file.\n' >"$d/README.md"
    list="$(make_list "$d/l" "$d/README.md")"
    rc=0
    out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" /usr/bin/env PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" || rc=$?
    assert_exit 0 "$rc" "okf: a repo with no bundle exits 0 (bash)"
    assert_output_empty "$out" "okf: a repo with no bundle reports nothing (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc=0
        out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" python3 "$SK/patterns.py" "$list" 2>/dev/null)" || rc=$?
        assert_exit 0 "$rc" "okf: a repo with no bundle exits 0 (python)"
        assert_output_empty "$out" "okf: a repo with no bundle reports nothing (python)"
    fi

    # An EMPTY root means no bundle is configured: silent, and still exit 0.
    b="$(fresh_bundle)"
    command printf -- '---\ndescription: no type\n---\n\nBody.\n' >"$b/no-type.md"
    list="$(make_list "$b/../../../l" "$b/no-type.md")"
    rc=0
    out="$(OKF_BUNDLE_ROOT="" /usr/bin/env PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" || rc=$?
    assert_exit 0 "$rc" "okf: an empty bundle root exits 0 (bash)"
    assert_output_empty "$out" "okf: an empty bundle root disables classification (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc=0
        out="$(OKF_BUNDLE_ROOT="" python3 "$SK/patterns.py" "$list" 2>/dev/null)" || rc=$?
        assert_exit 0 "$rc" "okf: an empty bundle root exits 0 (python)"
        assert_output_empty "$out" "okf: an empty bundle root disables classification (python)"
    fi

    # ROOT NORMALIZATION: every spelling of one root must decide ALIKE. An
    # unnormalized root would simply miss, emit nothing, and still exit 0 — a
    # silent fail-open indistinguishable from a clean bundle (#662).
    for alt in "$FIXTURE_ROOT" "./$FIXTURE_ROOT" "$FIXTURE_ROOT/"; do
        assert_contains \
            "$(OKF_BUNDLE_ROOT="$alt" run_impl sh "$list")" "okf-missing-type" \
            "okf: root spelling '$alt' still matches the bundle (bash)"
        if [ "$HAVE_PY" -eq 1 ]; then
            assert_contains \
                "$(OKF_BUNDLE_ROOT="$alt" run_impl py "$list")" "okf-missing-type" \
                "okf: root spelling '$alt' still matches the bundle (python)"
        fi
    done

    # MEMORY_BUNDLE_ROOT is the fallback when OKF_BUNDLE_ROOT is unset — the
    # shared convention with check-decomposition (#700), so one setting moves
    # both scanners.
    assert_contains \
        "$(/usr/bin/env -u OKF_BUNDLE_ROOT MEMORY_BUNDLE_ROOT="$FIXTURE_ROOT" \
            PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" \
        "okf-missing-type" \
        "okf: MEMORY_BUNDLE_ROOT is honored when OKF_BUNDLE_ROOT is unset (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_contains \
            "$(/usr/bin/env -u OKF_BUNDLE_ROOT MEMORY_BUNDLE_ROOT="$FIXTURE_ROOT" \
                python3 "$SK/patterns.py" "$list" 2>/dev/null)" \
            "okf-missing-type" \
            "okf: MEMORY_BUNDLE_ROOT is honored when OKF_BUNDLE_ROOT is unset (python)"
    fi

    # ...and OKF_BUNDLE_ROOT WINS when both are set. Without this, the two
    # variables could be silently interchangeable and the documented precedence
    # would be untested.
    assert_output_empty \
        "$(OKF_BUNDLE_ROOT="somewhere/else" MEMORY_BUNDLE_ROOT="$FIXTURE_ROOT" \
            /usr/bin/env PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" \
        "okf: OKF_BUNDLE_ROOT takes precedence over MEMORY_BUNDLE_ROOT (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="somewhere/else" MEMORY_BUNDLE_ROOT="$FIXTURE_ROOT" \
                python3 "$SK/patterns.py" "$list" 2>/dev/null)" \
            "okf: OKF_BUNDLE_ROOT takes precedence over MEMORY_BUNDLE_ROOT (python)"
    fi

    # A NON-markdown file inside the bundle is not OKF content and is skipped.
    b="$(fresh_bundle)"
    command printf -- 'type = not markdown\n' >"$b/notes.txt"
    list="$(make_list "$b/../../../l" "$b/notes.txt")"
    assert_no_rows "$list" "okf: a non-markdown file inside the bundle is skipped"
}

# ============================================================================
# FAIL LOUD — the TOOL side, kept strictly apart from bundle permissiveness
#
# Separate fixtures from test_permissive_conformance on purpose: the epic warns
# that conflating "the bundle declares something unfamiliar" (never fatal) with
# "the tool cannot run" (always fatal) is how this lands wrong. These assert the
# non-zero half.
# ============================================================================
test_fail_loud_runtime() {
    local b list rc out err

    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/ok.md"
    list="$(make_list "$b/../../../l" "$b/ok.md")"

    # A MALFORMED pin exits non-zero with an actionable message. Note the fixture
    # is a perfectly CONFORMANT bundle — so this cannot pass by accident on a
    # bundle-side finding; only the tool-side gate can produce it.
    rc=0
    err="$(OKF_PINNED_VERSION="not-a-version" /usr/bin/env PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$SK/patterns.sh" "$list" 2>&1 >/dev/null)" || rc=$?
    assert_exit 1 "$rc" "okf: a malformed version pin exits non-zero (bash)"
    assert_contains "$err" "ERROR" "okf: a malformed pin prints an error (bash)"
    assert_contains "$err" "not-a-version" "okf: the error names the offending pin (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc=0
        err="$(OKF_PINNED_VERSION="not-a-version" python3 "$SK/patterns.py" "$list" 2>&1 >/dev/null)" || rc=$?
        assert_exit 1 "$rc" "okf: a malformed version pin exits non-zero (python)"
        assert_contains "$err" "ERROR" "okf: a malformed pin prints an error (python)"
        assert_contains "$err" "not-a-version" "okf: the error names the offending pin (python)"
    fi

    # An UNRESOLVABLE pin — no env override, and a thresholds.yml that carries no
    # `okf.pinned_version`. Driven by pointing the scanner at a COPY of the skill
    # whose thresholds.yml has had the pin removed, since the real one always has
    # it. This is the arm that would otherwise only ever run in a broken checkout.
    local fake="$WORKDIR/fake-skill"
    command mkdir -p "$fake"
    # bundle_graph.py travels with patterns.py (#669) and bundle-graph.sh with
    # patterns.sh (#991): both are REQUIRED siblings, loaded at import/source
    # time rather than optional add-ons, so a copy of the skill without them is
    # not a copy of the skill. Omitting the python one made the pin assertions
    # fail on a ModuleNotFoundError — which would have passed the "exits
    # non-zero" half for entirely the wrong reason. The bash arm below now has
    # the same trap available to it: without bundle-graph.sh, patterns.sh exits
    # non-zero on its own missing-sibling guard instead of on the absent pin.
    command cp "$SK/patterns.py" "$SK/patterns.sh" "$SK/bundle_graph.py" \
        "$SK/bundle-graph.sh" "$fake/"
    command printf -- 'severity:\n  okf-missing-type:\n    absent_or_empty: medium\n' >"$fake/thresholds.yml"
    rc=0
    err="$(/usr/bin/env -u OKF_PINNED_VERSION PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$fake/patterns.sh" "$list" 2>&1 >/dev/null)" || rc=$?
    assert_exit 1 "$rc" "okf: an absent version pin exits non-zero (bash)"
    assert_contains "$err" "no OKF version pin" "okf: the absent-pin error is actionable (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc=0
        err="$(/usr/bin/env -u OKF_PINNED_VERSION python3 "$fake/patterns.py" "$list" 2>&1 >/dev/null)" || rc=$?
        assert_exit 1 "$rc" "okf: an absent version pin exits non-zero (python)"
        assert_contains "$err" "no OKF version pin" "okf: the absent-pin error is actionable (python)"
    fi

    # ...and the SAME copied skill with the pin RESTORED scans normally. Without
    # this, the two assertions above could pass because the copy is broken in
    # some unrelated way rather than because the pin is missing.
    command printf -- 'okf:\n  pinned_version: "0.2"\n' >"$fake/thresholds.yml"
    rc=0
    out="$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" /usr/bin/env -u OKF_PINNED_VERSION \
        PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$fake/patterns.sh" "$list" 2>/dev/null)" || rc=$?
    assert_exit 0 "$rc" "okf: restoring the pin makes the same copied skill scan (bash)"
    assert_output_empty "$out" "okf: ...and the conformant fixture stays silent (bash)"

    # Usage error: no argument.
    rc=0
    err="$(/usr/bin/env PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" </dev/null 2>&1 >/dev/null)" || rc=$?
    assert_exit 1 "$rc" "okf: no argument exits 1 (bash)"
    assert_contains "$err" "Usage" "okf: no argument prints usage (bash)"

    # File list not found.
    rc=0
    err="$(/usr/bin/env PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" \
        "$WORKDIR/nope.txt" 2>&1 >/dev/null)" || rc=$?
    assert_exit 1 "$rc" "okf: a missing file list exits 1 (bash)"
    assert_contains "$err" "not found" "okf: a missing file list says so (bash)"
}

# ============================================================================
# Evidence truncation parity — >80-char multibyte evidence, bash == python
# ============================================================================
# Drives emit()'s EVIDENCE_CAP=80 CHARACTER truncation and the bash
# truncate_chars char-vs-byte slicing (#17) for THIS port: a log.md heading
# padded past 80 characters with a multibyte em-dash. The two impls must emit
# byte-identical truncated evidence (char-count, not byte-count).
test_evidence_truncation_parity() {
    local b list long
    b="$(fresh_bundle)"
    long="$(command printf '%0.s—' $(command seq 1 60))"
    command printf -- '# Log\n\n## %s\n' "$long" >"$b/log.md"
    list="$(make_list "$b/../../../l" "$b/log.md")"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_equals \
            "$(emit_rows sh "$list" okf-reserved-file-structure)" \
            "$(emit_rows py "$list" okf-reserved-file-structure)" \
            "okf: >80-char multibyte evidence truncates identically (bash==python)"
    else
        skip_test "okf: truncation parity needs python3>=3.11 (bash path still runs)"
        emit_rows sh "$list" okf-reserved-file-structure >/dev/null
    fi
}

# ============================================================================
# PIN RESOLUTION PARITY — the two impls must resolve the pin IDENTICALLY
#
# Both cases here were live parity breaks found in pre-PR review. Neither is
# reachable through the ordinary fixtures: every other test either sets a
# well-formed OKF_PINNED_VERSION or leaves it unset, and the real thresholds.yml
# always parses. They matter because the pin decides which SIDE of the
# fail-loud/permissive split a run lands on, so a divergence here means the same
# environment scans clean under one runtime and dies under the other.
#
# Asserted on EXIT STATUS as well as output: the whole failure mode is one impl
# exiting 0 while the other exits 1, which a rows-only assertion cannot see.
# ============================================================================
test_pin_resolution_parity() {
    local b list rc_sh rc_py out_sh out_py cfg

    b="$(fresh_bundle)"
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/ok.md"
    list="$(make_list "$b/../../../l" "$b/ok.md")"

    # A WHITESPACE-ONLY override must be treated as unset by BOTH impls, so both
    # fall through to thresholds.yml. Bash tested the RAW value with `-n` (a
    # space is non-empty) while python applied .strip() first — so bash exited 1
    # "malformed pin" where python scanned normally. A CI template expanding to
    # nothing produces exactly this value.
    rc_sh=0
    out_sh="$(OKF_PINNED_VERSION=" " OKF_BUNDLE_ROOT="$FIXTURE_ROOT" \
        /usr/bin/env PATTERNS_FORCE_BASH=1 "$REAL_BASH" "$SK/patterns.sh" "$list" 2>/dev/null)" || rc_sh=$?
    assert_exit 0 "$rc_sh" "okf: a whitespace-only pin override falls through to thresholds.yml (bash)"
    assert_output_empty "$out_sh" "okf: ...and the conformant fixture stays silent (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc_py=0
        out_py="$(OKF_PINNED_VERSION=" " OKF_BUNDLE_ROOT="$FIXTURE_ROOT" \
            python3 "$SK/patterns.py" "$list" 2>/dev/null)" || rc_py=$?
        assert_exit 0 "$rc_py" "okf: a whitespace-only pin override falls through to thresholds.yml (python)"
        assert_output_empty "$out_py" "okf: ...and the conformant fixture stays silent (python)"
        assert_equals "$rc_sh" "$rc_py" "okf: both impls agree on a whitespace-only pin override"
        assert_equals "$out_sh" "$out_py" "okf: ...and both emit identical output under it"
    fi

    # A top-level LIST ITEM in thresholds.yml ends the `okf:` block in both
    # impls. Bash reset in_okf on its `-` case arm; python's guard skipped the
    # whole assignment for a `-` line and kept the PRIOR value — so python read
    # an indented pinned_version that bash had already stepped out of. The
    # config is documented as consumer-overridable, so its parse is a real
    # surface, and the two runtimes must not read one file differently.
    cfg="$WORKDIR/pin-parity"
    command mkdir -p "$cfg"
    # bundle_graph.py travels with patterns.py — see the note at the fake-skill
    # copy above; a skill copy missing it fails on an import, not on the pin.
    command cp "$SK/patterns.py" "$SK/patterns.sh" "$SK/bundle_graph.py" \
        "$SK/bundle-graph.sh" "$cfg/"
    command printf -- 'okf:\n  other: x\n- a top-level list item\n  pinned_version: "9.9"\n' \
        >"$cfg/thresholds.yml"
    rc_sh=0
    /usr/bin/env -u OKF_PINNED_VERSION PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$cfg/patterns.sh" "$list" >/dev/null 2>&1 || rc_sh=$?
    assert_exit 1 "$rc_sh" "okf: a top-level list item ends the okf: block — pin unresolvable (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc_py=0
        /usr/bin/env -u OKF_PINNED_VERSION python3 "$cfg/patterns.py" "$list" >/dev/null 2>&1 || rc_py=$?
        assert_exit 1 "$rc_py" "okf: a top-level list item ends the okf: block — pin unresolvable (python)"
        assert_equals "$rc_sh" "$rc_py" "okf: both impls step out of the okf: block at the same line"
    fi

    # ...and the SAME config WITHOUT the stray list item resolves in both, so the
    # two assertions above fail for the list item specifically rather than
    # because the copied skill is broken in some unrelated way.
    command printf -- 'okf:\n  other: x\n  pinned_version: "9.9"\n' >"$cfg/thresholds.yml"
    rc_sh=0
    /usr/bin/env -u OKF_PINNED_VERSION OKF_BUNDLE_ROOT="$FIXTURE_ROOT" PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$cfg/patterns.sh" "$list" >/dev/null 2>&1 || rc_sh=$?
    assert_exit 0 "$rc_sh" "okf: without the stray list item the same config resolves (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        rc_py=0
        /usr/bin/env -u OKF_PINNED_VERSION OKF_BUNDLE_ROOT="$FIXTURE_ROOT" \
            python3 "$cfg/patterns.py" "$list" >/dev/null 2>&1 || rc_py=$?
        assert_exit 0 "$rc_py" "okf: without the stray list item the same config resolves (python)"
    fi
}

# ============================================================================
# SLICE B (#669) — the whole-bundle graph + health pass.
#
# These categories are properties of the BUNDLE AS A GRAPH, which no per-file
# rule above can decide. Every one is a FINDING AT EXIT 0, exactly like the
# conformance categories: §11 forbids rejecting a bundle for broken links or a
# missing index, and a health observation is further still from a rejection.
# ============================================================================

# graph_bundle — a bundle with one index naming one real concept. The healthy
# baseline the graph fixtures perturb, so each asserts ONE deviation.
graph_bundle() {
    local b
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [Kept](kept.md) - a thing\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf '%s' "$b"
}

test_memory_orphan() {
    local b list

    # A concept no index names. THE central slice-B category: the file is
    # written, conformant, and unrecallable.
    b="$(graph_bundle)"
    command printf -- '---\ntype: reference\n---\n\nNobody points here.\n' >"$b/lonely.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-orphan "Concept is named by no index" \
        "okf: a concept no index names is an orphan"
    # ...and the INDEXED sibling in the same bundle is NOT reported. Without
    # this the fixture would pass on a detector that flags every concept.
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "kept.md" \
        "okf: an indexed concept is not an orphan (bash)"

    # §11: a bundle with NO index at all has no orphans. A bundle that does not
    # route through indexes is conformant, and reporting every concept in it is
    # the "fires on everything" failure.
    b="$(fresh_bundle)"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/solo.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-orphan "okf: no index in the bundle means no orphans"

    # A PLAIN-LIST INDEX WORKS TOO, not only a linked one. index_targets() falls
    # back to a bare `some-file.md` mention on any line carrying no markdown
    # link, and that fallback (python's _BARE_MD_RE with its negative
    # lookbehind, mirrored by the awk `n == 0` branch and its `pre ~` exclusion)
    # was reachable by no fixture in either runtime — the same untested-mirror
    # shape that produced this PR's two parity defects.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\nplain-listed.md\n\n* [Linked](linked.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/plain-listed.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/linked.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/unlisted.md"
    list="$(list_bundle "$b")"
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "plain-listed.md" \
        "okf: a bare-mention index line names its concept (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "plain-listed.md" \
            "okf: a bare-mention index line names its concept (python)"
    fi
    # Teeth: the genuinely unlisted concept in the SAME bundle still fires, so
    # this cannot pass by orphan detection going silent.
    assert_fires "$list" memory-orphan "unlisted.md" \
        "okf: ...and an unmentioned concept in the same bundle is still an orphan"

    # TWO BUNDLES IN ONE FILE LIST. The pass runs once per DISTINCT bundle
    # directory found in the list, and each concept is judged against ITS OWN
    # index — a monorepo shape, and the branch that separates "collect the
    # bundle dirs" from "resolve one root". Without it, a scanner that kept only
    # the first (or last) directory would look correct on every single-bundle
    # fixture above.
    local b2 both
    b="$(fresh_bundle)"
    b2="$(fresh_bundle)"
    command printf -- '# Index\n\n* [A](a.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/a.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/orphan1.md"
    command printf -- '# Index\n\n* [B](b.md) - x\n' >"$b2/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b2/b.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b2/orphan2.md"
    both="$(make_list "$b/../../../mb.txt" \
        "$b/MEMORY.md" "$b/a.md" "$b/orphan1.md" \
        "$b2/MEMORY.md" "$b2/b.md" "$b2/orphan2.md")"
    # Each bundle's own orphan is reported...
    assert_fires "$both" memory-orphan "orphan1.md" \
        "okf: the first bundle's orphan is found when two bundles share a file list"
    assert_fires "$both" memory-orphan "orphan2.md" \
        "okf: the second bundle's orphan is found too (the pass runs per bundle dir)"
    # ...and neither bundle's INDEXED concept is orphaned by the other's index,
    # which is what a single-root implementation would get wrong.
    assert_not_contains "$(emit_rows sh "$both" memory-orphan)" "/a.md" \
        "okf: a concept indexed in its own bundle is not orphaned by the other's index (bash)"

    # A DANGLING WIKI-LINK IS NOT A FINDING (#669 AC). OKF tolerates a link to
    # knowledge not yet written; this repo's own MEMORY.md tells authors to link
    # liberally to names that do not exist yet. Distinct from a dangling INDEX
    # line, which IS flagged (below).
    # OVERWRITE the indexed concept rather than appending: `>>` would have left
    # a second frontmatter block inside the body, making this an unparseable-
    # frontmatter fixture instead of a wiki-link one.
    b="$(graph_bundle)"
    command printf -- '---\ntype: reference\n---\n\nSee [[not-yet-written]].\n' >"$b/kept.md"
    list="$(make_list "$b/../../../wl" "$b/kept.md")"
    assert_no_rows "$list" "okf: a dangling [[wiki-link]] is tolerated, not flagged"
}

test_memory_dangling_index() {
    local b list

    # An index line promising a file that is not there.
    b="$(graph_bundle)"
    command printf -- '* [Ghost](ghost.md) - never written\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-dangling-index "ghost.md" \
        "okf: an index line naming an absent file fires"

    # An index naming ANOTHER INDEX is ordinary structure, not a dangling
    # pointer — a root index listing its sub-indexes is the documented shape.
    b="$(graph_bundle)"
    command printf -- '* [Sub](index-extra.md)\n' >>"$b/MEMORY.md"
    command printf -- '# Extra\n\n* [Kept](kept.md) - a thing\n' >"$b/index-extra.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-dangling-index \
        "okf: an index naming a sibling index is not dangling"

    # A FORM FEED IS NOT A LINE BREAK in a sub-index either (#1726). Python read
    # sub-indexes with splitlines() and reported line 3 where bash said 2, so
    # the LINE column is asserted per runtime, not only the category.
    b="$(graph_bundle)"
    command mkdir -p "$b/sub"
    command printf -- 'a\fb\n- [Gone](gone.md)\n' >"$b/sub/index.md"
    list="$(list_bundle "$b")"
    assert_equals "2" "$(emit_rows sh "$list" memory-dangling-index | command cut -f2)" \
        "okf: a sub-index line number counts newlines only (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_equals "2" "$(emit_rows py "$list" memory-dangling-index | command cut -f2)" \
            "okf: a sub-index line number counts newlines only (python)"
    fi
}

# §8 SUB-INDEX ROUTING (#934). The graph used to enumerate the ROOT LEVEL ONLY
# and key every target by BASENAME, so a root line naming `sub/index.md`
# collapsed to `index.md` — not a root-level concept — and every correctly
# nested bundle reported a dangling pointer. okf-migrate's move-concept
# transform produces exactly that shape, which is what forced the extension.
#
# The three claims that matter, and the third is the one that keeps this from
# being a blanket loosening: a directory WITHOUT an index.md is not judged at
# all, so a repo keeping unrelated markdown beside its bundle is not flooded.
test_subdirectory_index_routing() {
    local b list
    b="$(fresh_bundle)"
    command mkdir -p "$b/golem" "$b/loose"
    command printf -- '# Index\n\n* [Golem](golem/index.md) - bucket\n* [Root](root-concept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/root-concept.md"
    command printf -- '# Golem\n\n* [Nested](nested.md) - x\n' >"$b/golem/index.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/golem/nested.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/golem/unlisted.md"
    # A directory that never adopted an index.md — §8 makes the directory index
    # the routing mechanism, so there is nothing here to judge against.
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/loose/stray.md"
    list="$(list_bundle "$b")"

    # (1) A root line naming a PRESENT sub-index is structure, not a dangling
    # pointer — the regression this extension fixes.
    assert_not_contains "$(emit_rows sh "$list" memory-dangling-index)" "index.md" \
        "okf: a root line naming a present sub-index is not dangling (bash)"
    # (2) The sub-index routes its OWN directory: a concept it names is not an
    # orphan, and one it omits IS. Both halves, or the row could pass by the
    # whole directory going unexamined.
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "nested.md" \
        "okf: a concept its directory index names is not an orphan (bash)"
    assert_fires "$list" memory-orphan "unlisted.md" \
        "okf: ...and one that directory index omits IS an orphan"
    # (3) A directory with NO index.md is skipped entirely. Without this the
    # extension would report every stray markdown file in any repo that keeps
    # some beside its bundle — the "fires on everything" shape §11 forbids.
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "stray.md" \
        "okf: a directory with no index.md is not judged (bash)"

    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-dangling-index)" "index.md" \
            "okf: a root line naming a present sub-index is not dangling (python)"
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "nested.md" \
            "okf: a concept its directory index names is not an orphan (python)"
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "stray.md" \
            "okf: a directory with no index.md is not judged (python)"
    fi

    # A SYMLINKED SUBDIRECTORY IS NEVER DESCENDED — a safety boundary, not
    # tidiness, and the same line okf-migrate's collect_bundle draws on the write
    # side: this toolset runs against SOMEONE ELSE'"'"'S bundle. Both `os.path.isdir`
    # (python) and the `*/` glob (bash) FOLLOW a symlink, so `evil -> /elsewhere`
    # was descended and its files reported under the bundle'"'"'s own name.
    # Measured in BOTH runtimes before fixing.
    b="$(fresh_bundle)"
    command mkdir -p "$WORKDIR/outside.$$"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$WORKDIR/outside.$$/leaked-name.md"
    command printf -- '# evil\n\n* [Nope](nope.md) - x\n' >"$WORKDIR/outside.$$/index.md"
    command printf -- '# Index\n\n* [Evil](evil/index.md) - bucket\n' >"$b/MEMORY.md"
    command ln -s "$WORKDIR/outside.$$" "$b/evil"
    list="$(list_bundle "$b")"
    assert_not_contains "$(emit_rows sh "$list" memory-orphan)" "leaked-name.md" \
        "okf: a symlinked subdirectory is never descended (bash)"
    assert_not_contains "$(emit_rows sh "$list" memory-dangling-index)" "nope.md" \
        "okf: ...and its index is never read (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-orphan)" "leaked-name.md" \
            "okf: a symlinked subdirectory is never descended (python)"
    fi

    # THE ROOT LEVEL NEEDS THE SAME GUARD, and this case exists because the
    # first fix guarded only the level the finding NAMED (subdirectories). Both
    # `os.path.isfile` and `[ -f ]` follow a symlink, so a root-level
    # `leaked.md -> /outside/x.md` was admitted as a concept and READ — and the
    # health checks echo a memory's own stale_check into their evidence, so
    # off-root CONTENT was disclosed in the report. Measured in both runtimes.
    b="$(fresh_bundle)"
    command mkdir -p "$WORKDIR/offroot.$$"
    command printf -- '---\ntype: reference\nstale_after: 2020-01-01\nstale_check: OFFROOT-SENTINEL\n---\n\nBody.\n' \
        >"$WORKDIR/offroot.$$/secret.md"
    command printf -- '# Index\n\n* [Leaked](leaked.md) - x\n* [Kept](kept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command ln -s "$WORKDIR/offroot.$$/secret.md" "$b/leaked.md"
    list="$(list_bundle "$b")"
    assert_not_contains "$(emit_rows sh "$list" memory-stale)" "OFFROOT-SENTINEL" \
        "okf: a ROOT-LEVEL symlinked concept is never read (bash)"
    if [ "$HAVE_PY" -eq 1 ]; then
        assert_not_contains "$(emit_rows py "$list" memory-stale)" "OFFROOT-SENTINEL" \
            "okf: a ROOT-LEVEL symlinked concept is never read (python)"
    fi
    # TEETH, so this cannot pass by the whole pass having gone silent: a REAL
    # root-level concept carrying the same expired frontmatter DOES produce its
    # stale row. `kept.md` is named by the index, so orphan is the wrong
    # property to assert here — staleness is the one the symlink case suppresses.
    command printf -- '---\ntype: reference\nstale_after: 2020-01-01\nstale_check: INBUNDLE-SENTINEL\n---\n\nBody.\n' \
        >"$b/kept.md"
    list="$(list_bundle "$b")"
    assert_contains "$(emit_rows sh "$list" memory-stale)" "INBUNDLE-SENTINEL" \
        "okf: ...while a REAL root-level concept is still read and judged"

    # A SYMLINKED SUB-INDEX reads as ABSENT, not present. The walk skips it, so
    # counting it present would leave its directory silently unchecked while no
    # dangling row fired either — the gap reading as a clean pass.
    b="$(fresh_bundle)"
    command mkdir -p "$WORKDIR/offidx.$$" "$b/fake"
    command printf -- '# x\n' >"$WORKDIR/offidx.$$/index.md"
    command printf -- '# Index\n\n* [Fake](fake/index.md) - bucket\n' >"$b/MEMORY.md"
    command ln -s "$WORKDIR/offidx.$$/index.md" "$b/fake/index.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/fake/c.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-dangling-index "fake/index.md" \
        "okf: a SYMLINKED sub-index reads as absent, never silently present"

    # A root line naming an ABSENT sub-index is still dangling. Presence is what
    # the check tests, so without this the sub-index arm would be a blanket
    # exemption for anything ending in `/index.md`.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [Missing](gone/index.md) - bucket\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-dangling-index "gone/index.md" \
        "okf: a root line naming an ABSENT sub-index is still dangling"

    # ANY DEPTH (#1750). `a/b/index.md` was cut down to `index.md`, so a present
    # deep index was reported and a missing one was reported under the wrong name.
    # `/a/x/index.md` and `a/x/index.md` name one file here, so they give one row.
    b="$(fresh_bundle)"
    command mkdir -p "$b/a/b/c"
    command printf -- '# Deep\n' >"$b/a/b/index.md"
    command cp "$b/a/b/index.md" "$b/a/b/c/index.md"
    command printf -- '# Index\n\n* [B](a/b/index.md)\n* [C](/a/b/c/index.md)\n* [X](/a/x/index.md) [X](a/x/index.md)\n* [Y](./a/b/y/index.md)\n' >"$b/MEMORY.md"
    # A URL is no sub-index, extra slashes do not make a target absolute, and a path
    # that climbs out of the bundle is absent even when a file is there.
    command printf -- '* [U](https://x.test/s/index.md)\n* [S](//a/b/index.md)\n* [D](.//a/b/index.md)\n* [O](../%s/a/b/index.md)\n* [I](a/../a/b/index.md)\n' \
        "${b##*/}" >>"$b/MEMORY.md"
    # Nor is a file reached through a symlinked directory, even back out of it.
    command ln -s "$b/a" "$b/ln"
    command printf -- '* [L](ln/b/index.md)\n* [M](ln/../a/b/index.md)\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    local runtimes="sh" runtime expected
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    expected="5:Index names a subdirectory index that does not exist: a/x/index.md
6:Index names a subdirectory index that does not exist: a/b/y/index.md
7:Index names a file that does not exist: index.md
10:Index names a subdirectory index that does not exist: ../${b##*/}/a/b/index.md
12:Index names a subdirectory index that does not exist: ln/b/index.md
13:Index names a subdirectory index that does not exist: ln/../a/b/index.md"
    for runtime in $runtimes; do
        assert_equals "$(command printf '%s\n' "$expected" | LC_ALL=C command sort)" \
            "$(emit_rows "$runtime" "$list" memory-dangling-index |
                command awk -F'\t' '{ print $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: only a MISSING deep sub-index is dangling, under its full path ($runtime)"
    done
}

test_memory_multi_index() {
    local b list

    # One concept claimed by two DIFFERENT indexes.
    b="$(graph_bundle)"
    command printf -- '# Extra\n\n* [Kept](kept.md) - also here\n' >"$b/index-extra.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-multi-index "Concept is named by more than one index" \
        "okf: a concept in two indexes fires"
    # The evidence NAMES BOTH indexes — a row that said only "duplicated" would
    # leave the reader to find them.
    assert_fires "$list" memory-multi-index "index-extra.md" \
        "okf: the multi-index evidence names the second index"

    # One index naming the same concept TWICE is a duplicate line, not a
    # multi-index: the category is about two indexes claiming ownership, and
    # counting repeats would fire on any index that mentions a file in both a
    # heading and a list.
    b="$(graph_bundle)"
    command printf -- '* [Kept again](kept.md) - same index\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-multi-index \
        "okf: one index naming a concept twice is not a multi-index"
}

test_memory_stale() {
    local b list

    # THE DATE IS INJECTED, NEVER READ FROM THE CLOCK (#669 AC). The SAME
    # fixture is driven from both sides of its own stale_after, so the case
    # cannot rot into a false pass when the real date rolls past it — which is
    # exactly how a staleness test quietly stops testing anything.
    b="$(graph_bundle)"
    # The stale_check text is kept SHORT on purpose: evidence is capped at 80
    # CHARACTERS, and a longer quote is truncated mid-word, so an assertion on
    # the full sentence would fail for the cap rather than for the behavior.
    command printf -- '---\ntype: reference\nstale_after: 2026-06-30\nstale_check: "re-derive it"\n---\n\nBody.\n' >"$b/dated.md"
    command printf -- '* [Dated](dated.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"

    OKF_TODAY=2026-09-05 assert_fires "$list" memory-stale "past its stale_after" \
        "okf: a past stale_after fires when today is after it"
    # THE FINDING QUOTES THE MEMORY'S OWN stale_check (#669 AC) — that field
    # names the sentence to re-verify, which beats "may be out of date".
    OKF_TODAY=2026-09-05 assert_fires "$list" memory-stale "re-derive it" \
        "okf: the stale finding quotes the memory's own stale_check"
    # The SAME fixture, before the date: silent. This is the arm that proves the
    # date is genuinely injected rather than incidental.
    OKF_TODAY=2026-01-01 assert_silent "$list" memory-stale \
        "okf: the same fixture is silent when today precedes stale_after"

    # `status: deprecated` is stale regardless of any date.
    b="$(graph_bundle)"
    command printf -- '---\ntype: reference\nmetadata:\n  status: deprecated\n---\n\nBody.\n' >"$b/old.md"
    command printf -- '* [Old](old.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    OKF_TODAY=2026-01-01 assert_fires "$list" memory-stale "status: deprecated" \
        "okf: status deprecated is stale under a nested metadata block"
}

test_memory_missing_why() {
    local b list

    # A configured type whose required body sections are absent.
    b="$(graph_bundle)"
    command printf -- '---\ntype: feedback\n---\n\nGuidance with no why.\n' >"$b/fb.md"
    command printf -- '* [FB](fb.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-missing-why "**Why:**" \
        "okf: a feedback memory with no Why section fires"

    # The same type WITH both sections is silent — the arm that stops this
    # passing on a detector that fires for every configured type.
    b="$(graph_bundle)"
    command printf -- '---\ntype: feedback\n---\n\n**Why:** because.\n\n**How to apply:** like so.\n' >"$b/fb.md"
    command printf -- '* [FB](fb.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-missing-why \
        "okf: a feedback memory carrying both sections is silent"

    # AN UNCONFIGURED TYPE HAS NO REQUIREMENT — the portability default, and a
    # §4.1 obligation: types are not registered centrally and consumers must
    # tolerate unfamiliar ones, so requiring sections of a type nobody
    # configured would invent a rule the spec forbids.
    b="$(graph_bundle)"
    command printf -- '---\ntype: wholly-unfamiliar\n---\n\nNo sections at all.\n' >"$b/x.md"
    command printf -- '* [X](x.md) - a thing\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-missing-why \
        "okf: an unconfigured type carries no body requirement"

    # HEALTH IS CHECKED AT EVERY DEPTH, not only at the bundle root.
    #
    # The graph half of this pass learned to walk subdirectories (§8 routing)
    # while the health half kept iterating the root's concepts only — so a
    # concept STOPPED being health-checked the moment it was filed into a
    # directory, which is exactly what okf-migrate's move-concept does to a
    # whole bundle. Measured on this repo's own 260-file bundle with a mirror
    # taxonomy: 80 known memory-missing-why rows became 1, at exit 0. A
    # migration that silences 79 real findings while reporting success would
    # read as the migration having FIXED them.
    #
    # The nested concept is IDENTICAL in body to the root one above, so the
    # only thing under test is its depth.
    b="$(graph_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\ntype: feedback\n---\n\nGuidance with no why.\n' >"$b/sub/nested.md"
    command printf -- '# sub\n\n* [Nested](nested.md) - a thing\n' >"$b/sub/index.md"
    command printf -- '* [Sub](sub/index.md) - a bucket\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-missing-why "**Why:**" \
        "okf: a NESTED memory with no Why section fires too"

    # ...and staleness, the other health rule in the same loop, reaches nested
    # concepts as well — asserted separately because one could be fixed without
    # the other.
    b="$(graph_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '---\ntype: user\nstale_after: 2020-01-01\nstale_check: "re-derive the pin"\n---\n\nBody.\n' >"$b/sub/old.md"
    command printf -- '# sub\n\n* [Old](old.md) - a thing\n' >"$b/sub/index.md"
    command printf -- '* [Sub](sub/index.md) - a bucket\n' >>"$b/MEMORY.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-stale "re-derive the pin" \
        "okf: a NESTED memory past its stale_after fires too"

    # A DIRECTORY WITH NO index.md STAYS UNJUDGED, health included. The walk
    # skips it entirely — a directory that has not adopted §8 routing has no
    # claim to be checked against, and this is the boundary that keeps the pass
    # off every repo keeping unrelated markdown beside its bundle.
    b="$(graph_bundle)"
    command mkdir -p "$b/loose"
    command printf -- '---\ntype: feedback\n---\n\nGuidance with no why.\n' >"$b/loose/stray.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-missing-why \
        "okf: a directory with no index.md is not health-checked"
}

# ============================================================================
# EVERY DEPTH (#1761). Only first-level directories were walked, so a concept in
# `a/b/` got no graph or health check at all and a broken bundle read as clean.
test_every_directory_depth_is_walked() {
    local b list runtime runtimes="sh" typed='---\ntype: user\n---\n\nBody.\n'
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    # x/ and x/y/ have no index.md, so neither is judged. x/y/z/ below them is.
    command mkdir -p "$b/a/b/c d" "$b/x/y/z" "$b/a/.hidden" "$WORKDIR/deep-out.$$"
    command printf -- '# Index\n' >"$b/MEMORY.md"
    command printf -- '# D\n' | command tee "$b/a/index.md" "$b/a/b/c d/index.md" \
        "$b/x/y/z/index.md" "$b/a/.hidden/index.md" "$WORKDIR/deep-out.$$/index.md" >/dev/null
    command printf -- '# B\n\n* [Lost](lost.md)\n* [Old](old.md)\n* [Why](why.md)\n' >"$b/a/b/index.md"
    command printf -- "$typed" | command tee "$b/a/one.md" "$b/a/b/two.md" \
        "$b/a/b/c d/three.md" "$b/x/skip.md" "$b/x/y/skip.md" "$b/x/y/z/four.md" \
        "$b/a/.hidden/h.md" "$WORKDIR/deep-out.$$/leak.md" >/dev/null
    command printf -- '---\ntype: user\nstale_after: 2020-01-01\nstale_check: the pin\n---\n\nBody.\n' >"$b/a/b/old.md"
    command printf -- '---\ntype: feedback\n---\n\n**Why:** x\n' >"$b/a/b/why.md"
    # A symlinked directory below the first level is not followed either.
    command ln -s "$WORKDIR/deep-out.$$" "$b/a/b/ln"
    list="$(list_bundle "$b")"
    for runtime in $runtimes; do
        assert_equals "a/b/c d/three.md:1:Concept is named by no index
a/b/index.md:3:Index names a file that does not exist: lost.md
a/b/old.md:1:Memory is past its stale_after date (2020-01-01): the pin
a/b/two.md:1:Concept is named by no index
a/b/why.md:1:Body is missing a section required for this type: **How to apply:**
a/one.md:1:Concept is named by no index
x/y/z/four.md:1:Concept is named by no index" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' -v root="$b/" '$3 ~ /^memory-/ {
                    print substr($1, length(root) + 1) ":" $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: every directory depth is walked, and only judged with an index.md ($runtime)"
    done
}

# A SUBDIRECTORY'S INDEX NAMING A MISSING SUB-INDEX (#1764). Its targets were cut to
# `index.md` and skipped, so only the root index could report one.
test_a_subdirectory_index_reports_a_missing_sub_index() {
    local b list runtime runtimes="sh"
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    command mkdir -p "$b/a/b"
    command printf -- '* [A](a/index.md)\n' >"$b/index.md"
    # Line 3 holds only targets that exist. On line 4 each target would exist if it
    # were resolved from the other place: the bundle root, or this directory.
    command printf -- '* [B](b/index.md) [G](gone/index.md)\n* [G](./gone/index.md)\n* [T](../index.md) [B](/a/b/index.md) [S](index.md)\n* [R](/b/index.md) [D](a/b/index.md)\n* [O](../../%s/a/b/index.md) [L](ln/index.md)\n* [U](https://x.test/s/index.md)\n' \
        "${b##*/}" >"$b/a/index.md"
    command printf -- '* [C](../c/index.md)\n* [A](../index.md)\n' >"$b/a/b/index.md"
    command ln -s "$b/a/b" "$b/a/ln"
    list="$(list_bundle "$b")"
    for runtime in $runtimes; do
        assert_equals "$(command printf '%s\n' "a/b/index.md:1:../c/index.md" \
            "a/index.md:1:gone/index.md" "a/index.md:4:/b/index.md" "a/index.md:4:a/b/index.md" \
            "a/index.md:5:../../${b##*/}/a/b/index.md" "a/index.md:5:ln/index.md" |
            command sed 's/:\([^:]*\)$/:Index names a subdirectory index that does not exist: \1/' |
            LC_ALL=C command sort)" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' -v root="$b/" '$3 ~ /^memory-/ {
                    print substr($1, length(root) + 1) ":" $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: a subdirectory index's missing sub-index is reported, at any depth ($runtime)"
    done
}

# A NAME HOLDING A NEWLINE NEVER LEADS OUT OF THE BUNDLE. The bash twin keeps its lists
# one name per line, so `x<newline>..` read the bundle's parent, and the second half
# of a file name could reach a symlink the walk had skipped.
test_a_name_holding_a_newline_stays_in_the_bundle() {
    local b out list runtime runtimes="sh" nl=$'\n'
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    out="${b%/*}"
    command mkdir -p "$out/away" "$b/x$nl../away" "$b/y$nl.." "$b/sub"
    command printf -- '# I\n' | command tee "$out/index.md" "$out/away/index.md" \
        "$b/MEMORY.md" "$b/sub/index.md" >/dev/null
    command printf -- '---\ntype: user\nstatus: deprecated\nstale_check: LEAK\n---\n\nBody.\n' |
        command tee "$out/leak.md" "$out/away/leak.md" "$b/x${nl}ln.md" "$b/sub/x${nl}ln.md" >/dev/null
    command ln -s "$out/leak.md" "$b/ln.md"
    command ln -s "$out/leak.md" "$b/sub/ln.md"
    # The control: a row for this file proves that the pass ran.
    command printf -- '---\ntype: user\n---\n\nBody.\n' >"$b/sub/kept.md"
    list="$WORKDIR/newline-list.$$"
    command printf '%s\n' "$b/MEMORY.md" "$b/sub/index.md" "$b/sub/kept.md" >"$list"
    for runtime in $runtimes; do
        assert_equals "$b/sub/kept.md:Concept is named by no index" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' '$3 ~ /^memory-/ { print $1 ":" $4 }')" \
            "okf: a name holding a newline is skipped, never followed ($runtime)"
    done
}

# A TAB NEVER ADDS A COLUMN. A target such as `go<TAB>ne/index.md` moved the certainty
# to a sixth field, and the bash twin read `ne/index.md` as the line number.
test_a_tab_never_adds_a_column() {
    local b list runtime runtimes="sh" t=$'\t'
    [ "$HAVE_PY" -eq 0 ] || runtimes="sh py"
    b="$(fresh_bundle)"
    command mkdir -p "$b/a" "$b/d${t}x"
    command printf -- '* [A](a/index.md)\n* [G](go\tne/index.md) [H](mis\tsing.md)\n' >"$b/MEMORY.md"
    command printf -- '* [G](go\tHIGH/index.md) [H](mis\tsing.md)\n* [K](gone.md)\n' >"$b/a/index.md"
    command printf -- '# D\n' >"$b/d${t}x/index.md"
    command printf -- '---\ntype: user\n---\n\nBody.\n' |
        command tee "$b/r${t}s.md" "$b/a/r${t}s.md" "$b/d${t}x/c.md" >/dev/null
    command printf -- '---\ntype: user\nstale_after: 2020-01-01\nstale_check: one\ttwo\n---\n\nBody.\n' >"$b/a/old.md"
    list="$WORKDIR/tab-list.$$"
    command printf '%s\n' "$b/MEMORY.md" "$b/a/index.md" "$b/a/old.md" >"$list"
    for runtime in $runtimes; do
        assert_equals "5:a/index.md:2:Index names a file that does not exist: gone.md
5:a/old.md:1:Concept is named by no index
5:a/old.md:1:Memory is past its stale_after date (2020-01-01): one two" \
            "$(OKF_BUNDLE_ROOT="$FIXTURE_ROOT" run_impl "$runtime" "$list" |
                command awk -F'\t' -v root="$b/" '/\tmemory-/ {
                    print NF ":" substr($1, length(root) + 1) ":" $2 ":" $4 }' | LC_ALL=C command sort)" \
            "okf: every row has five columns, whatever holds a tab ($runtime)"
    done
}

# ============================================================================
# PORTABILITY (#669 AC) — a bundle with a DIFFERENT type vocabulary and
# DIFFERENT index naming validates correctly with ZERO code changes.
#
# This is the acceptance criterion that keeps librarian's own conventions as
# DEFAULTS rather than the contract. It is asserted by configuration alone.
# ============================================================================
test_health_is_configurable() {
    local b list

    b="$(fresh_bundle)"
    command printf -- '# Contents\n\n* [Alpha](alpha.md) - a thing\n' >"$b/toc.md"
    command printf -- '---\ntype: recipe\n---\n\nNo Why section anywhere.\n' >"$b/alpha.md"
    command printf -- '---\ntype: recipe\n---\n\nUnlisted.\n' >"$b/beta.md"
    list="$(list_bundle "$b")"

    # With the DEFAULT config, `toc.md` is not an index — so nothing routes, and
    # the no-index rule keeps orphan detection silent rather than reporting the
    # whole bundle. This arm is what makes the next one meaningful.
    assert_silent "$list" memory-orphan \
        "okf: an unrecognized index name leaves the bundle unrouted, not all-orphaned"

    # Naming the repo's real index makes the graph resolve: the listed concept
    # is fine, the unlisted one is an orphan. Configuration only.
    OKF_INDEX_NAMES="toc.md" assert_fires "$list" memory-orphan "beta.md" \
        "okf: a repo whose index is toc.md gets correct orphans by config alone"
    assert_not_contains "$(OKF_INDEX_NAMES="toc.md" emit_rows sh "$list" memory-orphan)" \
        "alpha.md" "okf: the concept toc.md names is not an orphan (bash)"

    # An unfamiliar type vocabulary produces NO body-requirement findings, with
    # no code change — `recipe` is configured nowhere.
    OKF_INDEX_NAMES="toc.md" assert_silent "$list" memory-missing-why \
        "okf: an unfamiliar type vocabulary yields no missing-why rows"

    # A CONFIGURED NAME CARRYING A GLOB METACHARACTER MUST STILL MATCH ITSELF.
    # An index literally called `notes[1].md` is a plain filename to its
    # operator, but reads as a character class to both fnmatch and bash `case` —
    # and `[1]` does not match the literal text `[1]`, so the file fails to
    # match its own configured name. The bundle's only index is then classified
    # as a concept: the index goes unread and EVERY memory is reported orphaned.
    #
    # Both impls got this identically wrong, so the parity gates stayed green
    # while neither worked — the shared-defect shape parity cannot see. Fixed by
    # trying literal equality for every name before any glob interpretation.
    b="$(fresh_bundle)"
    command printf -- '# Bracketed\n\n* [Alpha](alpha.md) - a thing\n' >"$b/notes[1].md"
    command printf -- '---\ntype: reference\n---\n\nIndexed.\n' >"$b/alpha.md"
    command printf -- '---\ntype: reference\n---\n\nNot indexed.\n' >"$b/gamma.md"
    list="$(list_bundle "$b")"
    # The index is READ: the concept it names is not an orphan...
    assert_not_contains "$(OKF_INDEX_NAMES="notes[1].md" emit_rows sh "$list" memory-orphan)" \
        "alpha.md" "okf: a bracketed index name matches itself, so its concept is indexed (bash)"
    # ...and the genuinely unindexed one still is, so this cannot pass by the
    # whole bundle simply going silent.
    OKF_INDEX_NAMES="notes[1].md" assert_fires "$list" memory-orphan "gamma.md" \
        "okf: with a bracketed index name the unindexed concept is still an orphan"
}

# ============================================================================
# FRONTMATTER SCOPING + KEY LOOKUP — two parity defects found by review cycle 1.
#
# Both are cases where bash and python read THE SAME FILE DIFFERENTLY, which the
# whole-repo differential could not catch because no file in this repo has the
# shape that triggers them. Each fixture below is built to be that shape.
# ============================================================================
test_frontmatter_scoping_parity() {
    local b list

    # (1) fm_get scoping. A bare key is visible at the TOP LEVEL or one level
    # under `metadata:` — NOT under an arbitrary parent, and not at any depth.
    # The bash twin used to strip indentation from every line and return the
    # first bare-key match anywhere, so a producer's own structured data under an
    # unrelated key was read as OKF metadata.
    b="$(graph_bundle)"
    command printf -- '* [Unrelated](unrelated.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nsome_other_block:\n  status: deprecated\n---\n\nBody.\n' \
        >"$b/unrelated.md"
    list="$(list_bundle "$b")"
    # `status: deprecated` under a NON-metadata parent must not make it stale.
    assert_silent "$list" memory-stale \
        "okf: a status under an unrelated nested block is not read as OKF metadata"

    # ...and the SAME key under `metadata:` IS read — otherwise the assertion
    # above would pass on a twin that simply stopped reading nested keys at all.
    b="$(graph_bundle)"
    command printf -- '* [Deprecated](dep.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nmetadata:\n  status: deprecated\n---\n\nBody.\n' \
        >"$b/dep.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-stale "status: deprecated" \
        "okf: the same key under metadata: IS read (the scoping is narrow, not off)"

    # (1b) DEPTH IS NOT LIMITED under `metadata:`. Both runtimes reset the
    # parent only on a top-level line, so a key TWO levels down still resolves.
    # Pinned because the code's comment once claimed a one-level limit it never
    # enforced: a maintainer "fixing" the code to match would have broken parity
    # with the python twin rather than restored it (#669 cycle 2).
    b="$(graph_bundle)"
    command printf -- '* [Deep](deep.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nmetadata:\n  sub:\n    status: deprecated\n---\n\nBody.\n' \
        >"$b/deep.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" memory-stale "status: deprecated" \
        "okf: a key two levels under metadata: still resolves (no depth limit, both impls)"

    # (1c) A VALUED top-level key CLOSES an open `metadata:` block, so an
    # indented line after it is out of scope. This targets the
    # `parent = (v == "") ? k : ""` reset specifically: with that reset removed,
    # every other fixture here still passes, because none places an indented
    # line after a VALUED top-level key that follows an open metadata: block.
    b="$(graph_bundle)"
    command printf -- '* [Closed](closed.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ntype: reference\nmetadata:\n  note: x\ntitle: closes the block\n  status: deprecated\n---\n\nBody.\n' \
        >"$b/closed.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" memory-stale \
        "okf: a valued top-level key closes the metadata block, so a later indented key is out of scope"

    # (2) A nested `type:` appearing BEFORE the real top-level one. The bash twin
    # returned the nested value, so a document legitimately declaring
    # `type: feedback` was reported okf-missing-type and never reached its
    # body-requirement check.
    b="$(graph_bundle)"
    command printf -- '* [Shadowed](shadow.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nsome_block:\n  type: nested-first\ntype: feedback\n---\n\nNo why here.\n' \
        >"$b/shadow.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" okf-missing-type \
        "okf: a nested type: does not shadow the real top-level one"
    assert_fires "$list" memory-missing-why "**Why:**" \
        "okf: ...and the top-level type still routes to its body requirement"
}

test_fm_has_finds_a_non_first_key() {
    local b list

    # fm_has matched `<TAB>key<TAB>` against the whole FM_KEYS blob, which can
    # only align on the FIRST row — every later row is preceded by a NEWLINE. So
    # any concept whose `type` was not the very first frontmatter key was
    # reported okf-missing-type despite declaring one.
    #
    # THE FIXTURE PUTS type LAST, which is the divergent case: a fixture with
    # `type` first passes with and without the fix. It has to be purpose-built —
    # this repo's bundle contains ZERO files of the triggering shape (all 217
    # typed memories nest `type` under `metadata:`), so neither the whole-repo
    # differential nor any real-bundle run could ever have surfaced it.
    b="$(graph_bundle)"
    command printf -- '* [Late](late.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nname: late-type\ndescription: type is the third key\ntype: reference\n---\n\nBody.\n' \
        >"$b/late.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" okf-missing-type \
        "okf: a type declared after other keys is found (fm_has is not first-row-only)"

    # Teeth: a concept that genuinely has NO type must still fire, so the
    # assertion above cannot pass by the detector going silent everywhere.
    b="$(graph_bundle)"
    command printf -- '* [None](none.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nname: no-type-at-all\ndescription: really none\n---\n\nBody.\n' \
        >"$b/none.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" okf-missing-type "no type key" \
        "okf: a concept with no type at all still fires"

    # A key whose NAME is a prefix of another must not be satisfied by it. The
    # row pattern ends at a TAB (`"$1$TAB"*`), which is what separates `type`
    # from `typeface`; a bare prefix match would report a typed concept for a
    # document that never declared one.
    b="$(graph_bundle)"
    command printf -- '* [Face](face.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\nname: prefix-only\ntypeface: serif\n---\n\nBody.\n' >"$b/face.md"
    list="$(list_bundle "$b")"
    assert_fires "$list" okf-missing-type "no type key" \
        "okf: a key that merely STARTS WITH the wanted name does not satisfy it"

    # A value CONTAINING a tab must not break row parsing: the row is
    # `key<TAB>value<TAB>line`, so an embedded tab makes extra fields, and only
    # the leading `key<TAB>` anchor keeps the lookup correct.
    b="$(graph_bundle)"
    command printf -- '* [Tabbed](tabbed.md) - x\n' >>"$b/MEMORY.md"
    command printf -- '---\ndescription: has\ta\tembedded tabs\ntype: reference\n---\n\nBody.\n' \
        >"$b/tabbed.md"
    list="$(list_bundle "$b")"
    assert_silent "$list" okf-missing-type \
        "okf: a tab inside an earlier value does not hide a later type key"
}

# ============================================================================
# A CONFIGURED INDEX NAME THAT IS ALSO A GLOB matches itself, in bash (#669).
#
# tests/python/test_bundle_graph.py calls the python helpers directly. Sourcing
# patterns.sh would execute it, so the bash twin is driven through the scanner
# with an OKF_INDEX_NAMES override.
# ============================================================================
test_bracketed_index_name_in_bash() {
    local b list
    b="$(fresh_bundle)"
    command printf -- '# Bracketed\n\n* [Alpha](alpha.md) - a thing\n' >"$b/notes[1].md"
    command printf -- '---\ntype: reference\n---\n\nIndexed.\n' >"$b/alpha.md"
    command printf -- '---\ntype: reference\n---\n\nUnindexed.\n' >"$b/beta.md"
    list="$(list_bundle "$b")"
    # The bracketed name is honored as an index: its concept is not an orphan,
    # and the file it does NOT name still is.
    assert_not_contains "$(OKF_INDEX_NAMES="notes[1].md" emit_rows sh "$list" memory-orphan)" \
        "alpha.md" "okf/unit: bash honors a bracketed index name (bash)"
    OKF_INDEX_NAMES="notes[1].md" assert_fires "$list" memory-orphan "beta.md" \
        "okf/unit: bash still reports the genuinely unindexed concept (bash)"
}

# ============================================================================
# DELEGATION PIN (#669) — index SIZING belongs to check-decomposition.
#
# `memory-index-bloat` and the topic-clustered split recommendation are
# deliberately NOT implemented here: check-decomposition already emits both, and
# a second detector would fork the one authoritative prose-threshold table that
# #663/#589 exist to keep singular.
#
# That delegation is only safe while the upstream scanner actually still emits
# those rows. This test is what stops the delegation decaying into a silent gap
# — the absence of slice-B code would otherwise read as a missing feature to a
# future reader, and nothing would fail if upstream stopped emitting.
# ============================================================================
test_index_sizing_is_delegated() {
    local decomp="$SKILLS_DIR/check-decomposition/patterns.sh" b list out i

    if [ ! -f "$decomp" ]; then
        skip_test "check-decomposition is not installed alongside this skill"
        return
    fi

    b="$(fresh_bundle)"
    # An index over the memory_index high budget (250) with three clear topic
    # clusters for the seam finder to name.
    {
        command printf -- '# Memory index\n\n'
        command printf -- '## Alpha topics\n'
        i=0
        while [ "$i" -lt 90 ]; do
            command printf -- '* [Alpha %s](alpha-%s.md) - hook\n' "$i" "$i"
            i=$((i + 1))
        done
        command printf -- '\n## Beta topics\n'
        i=0
        while [ "$i" -lt 90 ]; do
            command printf -- '* [Beta %s](beta-%s.md) - hook\n' "$i" "$i"
            i=$((i + 1))
        done
        command printf -- '\n## Gamma topics\n'
        i=0
        while [ "$i" -lt 90 ]; do
            command printf -- '* [Gamma %s](gamma-%s.md) - hook\n' "$i" "$i"
            i=$((i + 1))
        done
    } >"$b/MEMORY.md"
    list="$(make_list "$b/../../../dl" "$b/MEMORY.md")"

    out="$(MEMORY_BUNDLE_ROOT="$FIXTURE_ROOT" PATTERNS_FORCE_BASH=1 \
        "$REAL_BASH" "$decomp" "$list" 2>/dev/null)"

    assert_contains "$out" "ai-file-bloat" \
        "okf: check-decomposition still sizes an oversized memory index (delegated)"
    assert_contains "$out" "memory index" \
        "okf: the delegated row is typed as a memory index, not generic prose"
    assert_contains "$out" "decomposition-seam" \
        "okf: check-decomposition still recommends a split for it (delegated)"
    # The AC is that the recommendation names CONCRETE CLUSTERS rather than
    # saying "consider splitting" — assert a cluster name, not just the row.
    assert_contains "$out" "alpha_topics" \
        "okf: the delegated split recommendation names concrete topic clusters"

    # ...and THIS scanner stays out of it: no index-sizing category of its own.
    assert_silent "$list" memory-index-bloat \
        "okf: check-okf-conformance does not emit its own index-bloat row"
}

# ============================================================================
# A CONFIGURED INDEX NAME IS ROUTED AS AN INDEX, NOT AS A CONCEPT (#696).
#
# The conformance pass used to route on the LITERAL `index.md`, while the
# slice-B graph pass partitioned indexes with the CONFIGURABLE
# health.index_names. So a bundle whose index is `MEMORY.md` or
# `index-<topic>.md` -- both of them this scanner's own shipped defaults -- had
# its indexes handed to scan_concept, which demands the frontmatter §8 says an
# index must NOT carry. One scanner, two disagreeing answers for one file.
#
# Measured on this repo before the fix: ALL SIX baselined
# okf-unparseable-frontmatter findings were this false positive (MEMORY.md plus
# five index-*.md) and ZERO were genuine, so tests/okf-bundle.baseline dropped
# 6 -> 0 with the fix.
#
# WHY NO EXISTING FIXTURE CAUGHT IT, and what that dictates about this one:
# every graph fixture asserts through emit_rows, which filters BY CATEGORY. The
# spurious row was an okf-unparseable-frontmatter emitted while the test was
# looking at memory-orphan, so a per-category assertion could never see it. This
# fixture therefore uses assert_no_rows -- UNFILTERED, the whole scanner's output
# -- because a filtered assertion here would reproduce exactly the blindness that
# let the defect ship.
#
# It also asserts each runtime SEPARATELY (assert_no_rows checks bash and python
# independently) rather than comparing them to each other: both impls carried
# this defect identically, which is why validate-python-ports.sh's same-output
# parity passed it green. Parity cannot be the evidence for a shared defect.
# ============================================================================
test_configured_index_name_is_not_a_concept() {
    local b list

    # MEMORY.md + index-<topic>.md, each carrying NO frontmatter (§8's normal
    # conformant case), each naming the concept so no orphan row can arise.
    b="$(fresh_bundle)"
    command printf -- '# Root\n\n* [Sub](index-topic.md) - a sub-index\n' >"$b/MEMORY.md"
    command printf -- '# Topic\n\n* [Kept](kept.md) - a thing\n' >"$b/index-topic.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    list="$(list_bundle "$b")"
    assert_no_rows "$list" \
        "okf: a bundle indexed by MEMORY.md + index-*.md produces ZERO findings"

    # The routing follows CONFIG, not a second hardcoded list: under a custom
    # $OKF_INDEX_NAMES the custom name is the index and MEMORY.md is a concept
    # (so MEMORY.md, having no frontmatter, now legitimately DOES fire).
    b="$(fresh_bundle)"
    command printf -- '# Toc\n\n* [Kept](kept.md) - a thing\n' >"$b/toc.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    list="$(list_bundle "$b")"
    OKF_INDEX_NAMES="toc.md" assert_no_rows "$list" \
        "okf: a repo whose index is toc.md gets ZERO findings by config alone"

    # log.md stays reserved by §3.1 regardless of the index config -- it is a
    # changelog, never an index, and never a concept.
    b="$(fresh_bundle)"
    command printf -- '# Index\n\n* [Kept](kept.md) - a thing\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf -- '# Log\n\n## 2026-09-10\n* **Creation**: made a thing.\n' >"$b/log.md"
    list="$(list_bundle "$b")"
    assert_no_rows "$list" \
        "okf: log.md is still reserved (not an index, not a concept) after the routing fix"

    # THE ROUTING IS ROOT-SCOPED, matching the graph pass. is_index() compares
    # BASENAMES and the default config ships the glob `index-*.md`, so an unscoped
    # routing sends a NESTED concept that merely matches that glob to scan_index --
    # suppressing its §11 `type` check (a false negative) AND emitting a spurious
    # okf-reserved-file-structure row. Measured on the first cut of this fix: it
    # did exactly that, so this case is a regression fixture, not a hypothetical.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Sub](sub/index-of-known-issues.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nA concept merely NAMED like an index.\n' \
        >"$b/sub/index-of-known-issues.md"
    list="$(make_list "$b/../../../nested.txt" \
        "$b/MEMORY.md" "$b/sub/index-of-known-issues.md")"
    # Scoped to the routing categories rather than assert_no_rows: the graph pass
    # resolves index lines against the bundle root, so a nested target yields an
    # unrelated memory-dangling-index row here. Asserting silence on the two
    # categories the ROUTING decides keeps the claim about routing.
    assert_silent "$list" okf-reserved-file-structure \
        "okf: a NESTED file matching index-*.md is not treated as an index (no reserved-file row)"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: ...and it is not demanded to be frontmatter-free either"

    # ...and the §11 type check is genuinely still applied to it -- the false
    # NEGATIVE half, which assert_no_rows above cannot see on a conformant file.
    # Same nested path, type removed: the row must appear.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Sub](sub/index-of-known-issues.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntitle: no type here\n---\n\nBody.\n' \
        >"$b/sub/index-of-known-issues.md"
    list="$(make_list "$b/../../../nested-untyped.txt" \
        "$b/MEMORY.md" "$b/sub/index-of-known-issues.md")"
    assert_fires "$list" okf-missing-type "index-of-known-issues.md" \
        "okf: a nested index-named concept is STILL type-checked (no false negative)"

    # `index.md` itself stays an index at ANY depth -- §3.1 reserves that name
    # hierarchy-wide, so the root scoping must NOT demote a nested one to concept
    # (which would demand frontmatter §8 forbids it from carrying).
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Kept](kept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf -- '# Sub index\n\n* [Thing](thing.md) - x\n' >"$b/sub/index.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/sub/thing.md"
    list="$(make_list "$b/../../../nested-index.txt" \
        "$b/MEMORY.md" "$b/kept.md" "$b/sub/index.md" "$b/sub/thing.md")"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: a nested index.md stays an index at any depth (§3.1 reserves it)"

    # THE ROOT SCOPING MUST HOLD UNDER EVERY SPELLING OF THE ROOT. The routing
    # predicate calls is_bundle_root_file, which branches on how BUNDLE_ROOT is
    # written (`$ROOT/*` vs `*/$ROOT/*`, trailing slash, `./` prefix). Fixtures
    # that only ever use one spelling would pass while a real repo's index is
    # misclassified under a differently-spelled root -- the same surface
    # test_bundle_discovery's own alt-spelling loop exists to pin.
    #
    # Behavioral, not textual: each spelling runs the REAL scanner and asserts on
    # its rows. The nested glob-named concept must stay a CONCEPT (no reserved-file
    # row) under all three.
    b="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# Root\n\n* [Kept](kept.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/kept.md"
    command printf -- '---\ntype: reference\n---\n\nNested, merely NAMED like an index.\n' \
        >"$b/sub/index-of-known-issues.md"
    list="$(make_list "$b/../../../rootspell.txt" \
        "$b/MEMORY.md" "$b/kept.md" "$b/sub/index-of-known-issues.md")"
    for alt in "$FIXTURE_ROOT" "./$FIXTURE_ROOT" "$FIXTURE_ROOT/"; do
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="$alt" run_impl sh "$list" |
                command awk -F '\t' '$3 == "okf-reserved-file-structure"')" \
            "okf: root spelling '$alt' keeps a nested index-named file a concept (bash)"
        if [ "$HAVE_PY" -eq 1 ]; then
            assert_output_empty \
                "$(OKF_BUNDLE_ROOT="$alt" run_impl py "$list" |
                    command awk -F '\t' '$3 == "okf-reserved-file-structure"')" \
                "okf: root spelling '$alt' keeps a nested index-named file a concept (python)"
        fi
    done

    # ...and the ROOT-level index is still routed as an index under each spelling
    # -- the other direction, which the absence assertion above cannot show. A
    # frontmatter-free MEMORY.md would fire okf-unparseable-frontmatter if it were
    # ever demoted to a concept, so silence here is the positive signal.
    for alt in "$FIXTURE_ROOT" "./$FIXTURE_ROOT" "$FIXTURE_ROOT/"; do
        assert_output_empty \
            "$(OKF_BUNDLE_ROOT="$alt" run_impl sh "$list" |
                command awk -F '\t' '$3 == "okf-unparseable-frontmatter"')" \
            "okf: root spelling '$alt' still routes the ROOT MEMORY.md as an index (bash)"
    done

    # TWO BUNDLES IN ONE FILE LIST: each configured index must be judged against
    # ITS OWN root, not the other's. Mirrors test_memory_orphan's two-bundle shape.
    local b2
    b="$(fresh_bundle)"
    b2="$(fresh_bundle)"
    command mkdir -p "$b/sub"
    command printf -- '# A\n\n* [Ka](ka.md) - x\n' >"$b/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b/ka.md"
    command printf -- '---\ntype: reference\n---\n\nNested concept.\n' \
        >"$b/sub/index-nested.md"
    command printf -- '# B\n\n* [Kb](kb.md) - x\n' >"$b2/MEMORY.md"
    command printf -- '---\ntype: reference\n---\n\nBody.\n' >"$b2/kb.md"
    list="$(make_list "$b/../../../twobundles.txt" \
        "$b/MEMORY.md" "$b/ka.md" "$b/sub/index-nested.md" \
        "$b2/MEMORY.md" "$b2/kb.md")"
    assert_silent "$list" okf-reserved-file-structure \
        "okf: two bundles in one list — each index judged against its own root"
    assert_silent "$list" okf-unparseable-frontmatter \
        "okf: ...and neither root index is demoted to a concept"
}

run_test test_healthy_bundle_is_silent "check-okf-conformance: a conformant bundle produces ZERO findings"
run_test test_missing_type "check-okf-conformance: absent / empty / whitespace-only type"
run_test test_unparseable_frontmatter "check-okf-conformance: absent, unterminated, and malformed frontmatter"
run_test test_reserved_file_structure "check-okf-conformance: index.md §8 + log.md §9 + reserved-file exemption"
run_test test_configured_index_name_is_not_a_concept "check-okf-conformance: a CONFIGURED index name routes as an index, not a concept (#696)"
run_test test_version_drift "check-okf-conformance: drift is LOW at exit 0, and the pin has ONE source"
run_test test_permissive_conformance "check-okf-conformance: §11 MUST-NOTs stay silent (unknown type, extra keys, broken links)"
run_test test_bundle_discovery "check-okf-conformance: root override, normalization, precedence, no-bundle exit 0"
run_test test_fail_loud_runtime "check-okf-conformance: unresolvable pin / usage / missing list fail LOUD and non-zero"
run_test test_pin_resolution_parity "check-okf-conformance: bash/python resolve the version pin identically"
run_test test_evidence_truncation_parity "check-okf-conformance: >80-char multibyte evidence truncation parity"
run_test test_memory_orphan "check-okf-conformance: orphans, the no-index rule, and tolerated [[wiki-links]]"
run_test test_memory_dangling_index "check-okf-conformance: a dangling index line vs an index naming an index"
run_test test_subdirectory_index_routing "check-okf-conformance: §8 sub-index routing — each directory judged against its own index.md"
run_test test_memory_multi_index "check-okf-conformance: two indexes claiming one concept vs a repeated line"
run_test test_memory_stale "check-okf-conformance: staleness against an INJECTED date, quoting stale_check"
run_test test_memory_missing_why "check-okf-conformance: per-type body requirements, and unconfigured types"
run_test test_every_directory_depth_is_walked "check-okf-conformance: graph and health checks reach every directory depth (#1761)"
run_test test_a_name_holding_a_newline_stays_in_the_bundle "check-okf-conformance: a name holding a newline never leads out of the bundle"
run_test test_a_tab_never_adds_a_column "check-okf-conformance: a tab in a name, target or stale_check never adds a column"
run_test test_a_subdirectory_index_reports_a_missing_sub_index "check-okf-conformance: a subdirectory index naming a missing sub-index is reported (#1764)"
run_test test_health_is_configurable "check-okf-conformance: a foreign vocabulary + index naming works by config alone"
run_test test_frontmatter_scoping_parity "check-okf-conformance: frontmatter keys are metadata-scoped, and a nested type does not shadow"
run_test test_fm_has_finds_a_non_first_key "check-okf-conformance: a type declared after other keys is found (fm_has row boundary)"
run_test test_bracketed_index_name_in_bash "check-okf-conformance: a bracketed index name matches itself (bash)"
run_test test_index_sizing_is_delegated "check-okf-conformance: index sizing stays delegated to check-decomposition"

generate_report
