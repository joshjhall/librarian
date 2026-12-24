# shellcheck shell=bash
# check-okf-conformance — the TOOL side (#668).
#
# Fragment of tests/validate-okf-detectors.sh. Sourced, not executed.
#
# Bundle discovery, the loud failures, version-pin resolution, and evidence
# truncation: how the scanner runs, rather than what it says about a concept.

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
