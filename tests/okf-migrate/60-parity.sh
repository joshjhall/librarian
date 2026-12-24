# shellcheck shell=bash
# okf-migrate — bash <-> python parity.
#
# Fragment of tests/validate-okf-migrate.sh. Sourced, not executed.
#
# WHY PARITY LIVES HERE rather than in tests/validate-python-ports.sh: that
# gate's contract is FILE-LIST shaped (argv[1] is a list of paths; no args ->
# exit 1 + Usage; empty list -> exit 0 silent), and its scope rule says plainly
# that a port with a different CLI shape must be pinned by its own suite instead
# of being bent to fit. A mode-shaped CLI is exactly that case — the same call
# split-verify.{py,sh} made and records.
#
# WHAT PARITY DOES NOT PROVE (#684): a defect present in BOTH impls passes,
# because this compares them to each other and never to what the transform was
# meant to do. That is why the correctness assertions live in fragments 20-50
# and this one only asserts agreement — the two kinds of check are not
# substitutes.
#
# The APPLIED-TREE case is the one that matters most: check and plan agreement
# is agreement about a REPORT, while tree agreement is agreement about what the
# tool actually did to someone's files.

parity_bundle() {
    local root
    root="$(fresh_bundle "$WORKDIR")"
    write_concept "$root" "alpha.md" '---
type: reference
---

See [[beta]] and [[missing-one|the missing one]].'
    write_concept "$root" "beta.md" '---
name: beta
metadata:
  type: project
---

Body.'
    write_concept "$root" "feedback/lesson.md" '---
name: lesson
---

Lesson body.'
    # A file needing TWO transforms at once — an insert near the top and a
    # replace further down. This is the shape that caught a real divergence: the
    # two runtimes agreed on every REPORT while the bash writer applied the
    # edits in the wrong order and corrupted the body. Keeping it in the parity
    # bundle means the applied-tree case guards the ordering too.
    write_concept "$root" "multi.md" '---
name: multi
metadata:
  type: project
---

line one
See [[beta]] here.
line three'
    command printf '%s' "$root"
}

test_parity_check_mode() {
    local root py sh
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    root="$(parity_bundle)"
    run_py check "$root"
    py="$OKF_OUT"
    run_sh check "$root"
    sh="$OKF_OUT"
    assert_equals "$py" "$sh" "bash and python agree byte-for-byte in check mode"
    assert_not_empty "$py" "the comparison ran against real output, not two empty strings"
}

test_parity_plan_mode() {
    local root py sh
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    root="$(parity_bundle)"
    run_py plan "$root"
    py="$OKF_OUT"
    run_sh plan "$root"
    sh="$OKF_OUT"
    assert_equals "$py" "$sh" "bash and python agree byte-for-byte in plan mode"
    assert_contains "$py" "@@ " "the compared output actually contained hunks (vacuity guard)"
}

test_parity_applied_tree() {
    local py_root sh_root py_digest sh_digest
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    py_root="$(parity_bundle)"
    sh_root="$(parity_bundle)"

    run_py apply "$py_root" --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "the python apply succeeded"
    run_sh apply "$sh_root" --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "the bash apply succeeded"

    py_digest="$(tree_digest "$py_root")"
    sh_digest="$(tree_digest "$sh_root")"

    # THE STRONGEST PARITY CLAIM in this suite: the two runtimes did the same
    # thing to the files, not merely said the same thing about them. A report
    # can agree while the writers diverge — a wrong line number, a shifted
    # insert, a differently-escaped body — and only this case would catch it.
    assert_equals "$py_digest" "$sh_digest" \
        "bash and python produce byte-identical applied trees"
    assert_contains "$py_digest" "okf_version" \
        "the compared trees actually contain a migration (vacuity guard)"
}

test_parity_refusal_exit_codes() {
    local root py_rc sh_rc
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi

    # Missing --confirm -> 2 in both.
    root="$(parity_bundle)"
    run_py apply "$root"
    py_rc="$OKF_RC"
    run_sh apply "$root"
    sh_rc="$OKF_RC"
    assert_equals "2" "$py_rc" "python refuses a bare apply with 2"
    assert_equals "$py_rc" "$sh_rc" "bash agrees on the missing-confirm code"

    # A plan-only transform -> 2 in both.
    run_py apply "$root" --transform split-index --confirm --allow-dirty
    py_rc="$OKF_RC"
    run_sh apply "$root" --transform split-index --confirm --allow-dirty
    sh_rc="$OKF_RC"
    assert_equals "2" "$py_rc" "python refuses a plan-only transform with 2"
    assert_equals "$py_rc" "$sh_rc" "bash agrees on the plan-only code"

    # A write through a DANGLING symlink -> 2 in both. The planned create sees no
    # index.md, so only the apply guard keeps the write inside the bundle.
    local run linked
    for run in run_py run_sh; do
        linked="$(fresh_bundle "$WORKDIR")"
        command printf -- '---\ntype: user\n---\n' >"$linked/a.md"
        command ln -s "$linked.outside" "$linked/index.md"
        "$run" apply "$linked" --transform adopt-bundle --confirm --allow-dirty
        assert_exit 2 "$OKF_RC" "$run refuses to write through a dangling symlink"
        assert_equals "absent" "$([ -e "$linked.outside" ] && echo present || echo absent)" \
            "$run: nothing was created outside the bundle"
    done

    # A move into a "directory" that is a file or a dangling symlink -> 2 in both,
    # before MEMORY.md (which sorts first) is rewritten.
    local cfg shape before
    cfg="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    write_taxonomy "$cfg" "file:new-*.md = zed"
    for run in run_py run_sh; do
        for shape in file dangling; do
            linked="$(fresh_bundle "$WORKDIR")"
            command printf -- '- [N](new-a.md) - n\n' >"$linked/MEMORY.md"
            command printf -- '---\ntype: user\n---\n' >"$linked/new-a.md"
            case "$shape" in
                file) command printf 'x\n' >"$linked/zed" ;;
                *) command ln -s missing "$linked/zed" ;;
            esac
            before="$(tree_digest "$linked")"
            OKF_MIGRATE_CONFIG_DIR="$cfg" \
                "$run" apply "$linked" --transform move-concept --confirm --allow-dirty
            assert_exit 2 "$OKF_RC" "$run: a $shape in place of the directory is refused"
            assert_equals "$before" "$(tree_digest "$linked")" "$run: $shape: nothing was written"
        done
    done

    # An ambiguity -> 3 in both. A DIFFERENT code from the refusals above, and
    # the impls must agree on which is which: a caller branches on these, so a
    # divergence would route one runtime's "needs a human" into the other's
    # "you have something to do".
    local amb
    amb="$(fresh_bundle "$WORKDIR")"
    write_concept "$amb" "unmatched.md" '---
name: unmatched
---

Body.'
    run_py apply "$amb" --transform backfill-type --confirm --allow-dirty
    py_rc="$OKF_RC"
    run_sh apply "$amb" --transform backfill-type --confirm --allow-dirty
    sh_rc="$OKF_RC"
    assert_equals "3" "$py_rc" "python reports an ambiguity as 3, distinct from a refusal"
    assert_equals "$py_rc" "$sh_rc" "bash agrees on the ambiguity code"
}

# type_rules_config RULE... — a config dir whose type_inference.rules is exactly
# RULE..., everything else shipped.
type_rules_config() {
    local dir
    dir="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    RULES="$(command printf '    - "%s"\n' "$@")" command awk '
        /^[^ #]/ { section = $0; in_rules = 0 }
        section == "type_inference:" && $0 == "  rules:" {
            print; print ENVIRON["RULES"]; in_rules = 1; next
        }
        in_rules && /^    - / { next }
        { print }' "$SKILL_DIR/thresholds.yml" >"$dir/thresholds.yml"
    command printf '%s' "$dir"
}

# A TYPE RULE WITH NO TARGET (#1726) is malformed, so it is skipped: alone it
# leaves the file ambiguous, and before a usable rule it does not shadow it.
test_parity_type_rule_with_an_empty_target() {
    local root before run OKF_MIGRATE_CONFIG_DIR
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    # shellcheck disable=SC2034  # OKF_MIGRATE_CONFIG_DIR is read by run_py/run_sh
    for run in run_py run_sh; do
        root="$(fresh_bundle "$WORKDIR")"
        write_concept "$root" "a.md" '---
name: a
---'
        before="$(tree_digest "$root")"

        OKF_MIGRATE_CONFIG_DIR="$(type_rules_config 'file:*.md =')"
        "$run" apply "$root" --transform backfill-type --confirm --allow-dirty
        assert_exit 3 "$OKF_RC" "$run: an empty target leaves the file ambiguous"
        assert_contains "$OKF_OUT" "no inference rule matched" \
            "$run: the refusal is the ambiguity, not a config failure"
        assert_equals "$before" "$(tree_digest "$root")" "$run: nothing was written"

        OKF_MIGRATE_CONFIG_DIR="$(type_rules_config 'file:*.md =' 'file:*.md = user')"
        "$run" apply "$root" --transform backfill-type --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$run: a later usable rule still applies"
        assert_contains "$(command cat "$root/a.md")" "type: user" \
            "$run: the later rule supplied the type"
    done
}

# assert_bytes FILE EXPECTED MSG — FILE holds exactly EXPECTED (a printf format).
# Compared through `od`, so a stray CR or missing final newline shows in the diff
# instead of being stripped by `$( )`.
assert_bytes() {
    # shellcheck disable=SC2059  # EXPECTED is a format on purpose
    assert_equals "$(command printf -- "$2" | command od -An -c)" \
        "$(command od -An -c <"$1")" "$3"
}

# A CRLF BUNDLE (#1727). Both runtimes wrote a bare LF here, so agreement alone
# could not see it: every file is asserted against its expected BYTES. The four
# transforms run as separate applies on one bundle, in this order: backfill-type
# inserts and replaces, wikilink-convert edits in place, move-concept appends to
# one CRLF index and creates a new LF one from a claimed CRLF line, and
# adopt-bundle creates an LF index.
test_parity_crlf_bundle_bytes() {
    local root run cfg
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    cfg="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    write_taxonomy "$cfg" "file:old-*.md = old" "file:new-*.md = new"
    # shellcheck disable=SC2034  # OKF_MIGRATE_CONFIG_DIR is read by run_py/run_sh
    local OKF_MIGRATE_CONFIG_DIR="$cfg"
    for run in run_py run_sh; do
        root="$(fresh_bundle "$WORKDIR")"
        command mkdir -p "$root/feedback" "$root/old"
        command printf -- '- [O](old-a.md) - o\r\n- [N](new-a.md) - n\r\n' >"$root/MEMORY.md"
        command printf -- '---\r\ntype: user\r\n---\r\n' >"$root/old-a.md"
        command printf -- '---\r\ntype: user\r\n---\r\n' >"$root/new-a.md"
        # Unterminated on purpose: the append must not leave a bare LF behind it.
        command printf -- '# Old\r\n\r\nHand-written.' >"$root/old/index.md"
        command printf -- '---\r\nname: a\r\n---\r\n[[ins]]\r\n' >"$root/feedback/ins.md"
        command printf -- '---\r\ntype:\r\n---\r\n' >"$root/feedback/rep.md"
        # Ends in a lone CR, so it needs only the LF.
        command printf -- '---\r\nname: c\r\n---\r\nend\r' >"$root/feedback/cr.md"

        "$run" apply "$root" --transform backfill-type --confirm --allow-dirty
        "$run" apply "$root" --transform wikilink-convert --confirm --allow-dirty
        "$run" apply "$root" --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$run: the CRLF bundle applies"
        assert_bytes "$root/feedback/ins.md" \
            '---\r\ntype: feedback\r\nname: a\r\n---\r\n[ins](/feedback/ins.md)\r\n' \
            "$run: an inserted type and a converted link end in CRLF"
        assert_bytes "$root/feedback/rep.md" '---\r\ntype: feedback\r\n---\r\n' \
            "$run: a replaced type ends in CRLF"
        assert_bytes "$root/feedback/cr.md" \
            '---\r\ntype: feedback\r\nname: c\r\n---\r\nend\r\n' \
            "$run: a last line ending in a lone CR gains only the LF"
        assert_bytes "$root/MEMORY.md" \
            '- [O](old/index.md) - o\r\n- [N](new/index.md) - n\r\n' \
            "$run: a repointed index line ends in CRLF"
        assert_bytes "$root/old/index.md" \
            '# Old\r\n\r\nHand-written.\r\n- [O](old-a.md) - o\r\n' \
            "$run: an appended index line ends in CRLF"
        assert_bytes "$root/new/index.md" '# new\n\n- [N](new-a.md) - n\n' \
            "$run: a new directory index is LF throughout"

        "$run" apply "$root" --transform adopt-bundle --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$run: adopt-bundle applies"
        # Non-empty first: a missing index would satisfy the no-CR check.
        assert_contains "$(command cat "$root/index.md")" "okf_version" \
            "$run: adopt-bundle wrote the index"
        assert_not_contains "$(command od -An -c <"$root/index.md")" '\r' \
            "$run: adopt-bundle writes an LF index with no mixed endings"
    done
}

# MIXED ENDINGS (#1727). A replaced line keeps ITS OWN ending, not the file's, and
# a line claimed from a CRLF index takes the LF of the index it is appended to. An
# inserted line takes the ending of the file's FIRST line, whatever follows it.
test_parity_mixed_line_endings_bytes() {
    local root run cfg
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    cfg="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    write_taxonomy "$cfg" "file:mid-*.md = mid"
    # shellcheck disable=SC2034  # OKF_MIGRATE_CONFIG_DIR is read by run_py/run_sh
    local OKF_MIGRATE_CONFIG_DIR="$cfg"
    for run in run_py run_sh; do
        root="$(fresh_bundle "$WORKDIR")"
        command mkdir -p "$root/feedback" "$root/mid"
        command printf -- '- [M](mid-a.md) - m\r\n' >"$root/MEMORY.md"
        command printf -- '---\ntype: user\n---\n' >"$root/mid-a.md"
        command printf -- '# Mid\n' >"$root/mid/index.md"
        command printf -- '---\r\ntype:\n---\r\n' >"$root/feedback/crlf.md"
        command printf -- '---\ntype:\r\n---\n' >"$root/feedback/lf.md"
        command printf -- '---\r\nname: a\n---\n' >"$root/feedback/ins-crlf.md"
        command printf -- '---\nname: a\r\n---\r\n' >"$root/feedback/ins-lf.md"

        "$run" apply "$root" --transform backfill-type --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$run: backfill-type applies to mixed files"
        assert_bytes "$root/feedback/crlf.md" '---\r\ntype: feedback\n---\r\n' \
            "$run: an LF line replaced in a CRLF file stays LF"
        assert_bytes "$root/feedback/lf.md" '---\ntype: feedback\r\n---\n' \
            "$run: a CRLF line replaced in an LF file stays CRLF"
        assert_bytes "$root/feedback/ins-crlf.md" \
            '---\r\ntype: feedback\r\nname: a\n---\n' \
            "$run: a line inserted after a CRLF first line ends in CRLF"
        assert_bytes "$root/feedback/ins-lf.md" \
            '---\ntype: feedback\nname: a\r\n---\r\n' \
            "$run: a line inserted after an LF first line ends in LF"

        "$run" apply "$root" --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$run: move-concept applies"
        assert_bytes "$root/mid/index.md" '# Mid\n- [M](mid-a.md) - m\n' \
            "$run: a CRLF line appended to an LF index takes its LF"
    done
}

# A FAILED LINE-ENDING PROBE STOPS THE APPLY (#1727). Read as "terminated" or as
# "LF file", it would write bare LFs into a CRLF file. The bash twin of
# test_a_failed_ending_check_writes_no_file: a stub on PATH fails only the probe's
# SECOND call and passes every other call through, so the first file is already
# rendered when the apply stops. Writing it would be a partial apply.
test_bash_failed_ending_probe_stops_the_apply() {
    local root before stub tool probe real cfg
    cfg="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    write_taxonomy "$cfg" "file:new-*.md = A"
    # shellcheck disable=SC2034  # OKF_MIGRATE_CONFIG_DIR is read by run_sh
    local OKF_MIGRATE_CONFIG_DIR="$cfg"
    for tool in head tail; do
        case "$tool" in head) probe='-n 1' ;; *) probe='-c 1' ;; esac
        real="$(command -v "$tool")"
        stub="$(command mktemp -d "$WORKDIR/stub.XXXXXX")"
        # `reached` proves the failing call was made; without it a PATH that never
        # took effect would look like some other failure.
        command cat >"$stub/$tool" <<STUB
#!/bin/sh
case "\$*" in "$probe "*/buf)
    if [ -e "$stub/first" ]; then : >"$stub/reached"; exit 1; fi
    : >"$stub/first"
    ;;
esac
exec "$real" "\$@"
STUB
        command chmod +x "$stub/$tool"
        root="$(fresh_bundle "$WORKDIR")"
        command mkdir -p "$root/feedback"
        command printf -- '---\r\nname: a\r\n---\r\nend' >"$root/feedback/a.md"
        command cp "$root/feedback/a.md" "$root/feedback/b.md"
        before="$(tree_digest "$root")"
        BASH_ENV="" PATH="$stub:$PATH" \
            run_sh apply "$root" --transform backfill-type --confirm --allow-dirty
        assert_file_exists "$stub/reached" "$tool: the second file's probe was the call that failed"
        assert_exit 1 "$OKF_RC" "$tool: a failed probe is a failed apply"
        assert_equals "$before" "$(tree_digest "$root")" "$tool: neither file was written"

        # A CREATE is held back too: A/index.md is rendered before MEMORY.md is
        # probed. `first` still exists, so this time the first probe fails.
        command rm -f "$stub/reached"
        root="$(fresh_bundle "$WORKDIR")"
        command printf -- '- [N](new-a.md) - n\r\n' >"$root/MEMORY.md"
        command printf -- '---\r\ntype: user\r\n---\r\n' >"$root/new-a.md"
        before="$(tree_digest "$root")"
        BASH_ENV="" PATH="$stub:$PATH" \
            run_sh apply "$root" --transform move-concept --confirm --allow-dirty
        assert_file_exists "$stub/reached" "$tool: the index probe was the call that failed"
        assert_exit 1 "$OKF_RC" "$tool: a failed probe stops the move"
        assert_equals "$before" "$(tree_digest "$root")" "$tool: no index was created"
    done
}

# AN UNREADABLE INDEX STOPS THE APPLY. Python read it as empty and replaced the
# operator's file with only the arriving line, at exit 0, where bash stopped.
test_parity_unreadable_index_stops_the_apply() {
    local root run cfg before
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    cfg="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    write_taxonomy "$cfg" "file:old-*.md = old"
    # shellcheck disable=SC2034  # OKF_MIGRATE_CONFIG_DIR is read by run_py/run_sh
    local OKF_MIGRATE_CONFIG_DIR="$cfg"
    for run in run_py run_sh; do
        root="$(fresh_bundle "$WORKDIR")"
        command mkdir -p "$root/old"
        command printf -- '- [O](old-a.md) - o\n' >"$root/MEMORY.md"
        command printf -- '---\ntype: user\n---\n' >"$root/old-a.md"
        command printf -- '# Old\n\nHand-written.\n' >"$root/old/index.md"
        before="$(tree_digest "$root")"
        # Write-only, so a runtime that ignores the failed read CAN overwrite it.
        command chmod 200 "$root/old/index.md"
        if [ -r "$root/old/index.md" ]; then
            skip_test "running as root — no file is unreadable"
            return
        fi
        "$run" apply "$root" --transform move-concept --confirm --allow-dirty
        command chmod 644 "$root/old/index.md"
        assert_exit 1 "$OKF_RC" "$run: an unreadable index is a failed apply"
        assert_equals "$before" "$(tree_digest "$root")" "$run: no file was written"
    done
}

# A CRLF LINE NAMING TWO MOVED CONCEPTS: the source line keeps its one CRLF, and
# each copy takes the ending of the index it lands in (#1727 with #1737).
test_parity_crlf_line_with_two_movers() {
    local root run cfg
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    cfg="$(command mktemp -d "$WORKDIR/cfg.XXXXXX")"
    write_taxonomy "$cfg" "file:old-*.md = old" "file:new-*.md = new"
    # shellcheck disable=SC2034  # OKF_MIGRATE_CONFIG_DIR is read by run_py/run_sh
    local OKF_MIGRATE_CONFIG_DIR="$cfg"
    for run in run_py run_sh; do
        root="$(fresh_bundle "$WORKDIR")"
        command mkdir -p "$root/old"
        command printf -- '- [N](new-a.md) and [O](old-a.md) - both\r\n' >"$root/MEMORY.md"
        command printf -- '---\ntype: user\n---\n' >"$root/old-a.md"
        command cp "$root/old-a.md" "$root/new-a.md"
        command printf -- '# Old\r\n' >"$root/old/index.md"
        "$run" apply "$root" --transform move-concept --confirm --allow-dirty
        assert_exit 0 "$OKF_RC" "$run: the move applies"
        assert_bytes "$root/MEMORY.md" \
            '- [N](new/index.md) and [O](old/index.md) - both\r\n' \
            "$run: the source line keeps one CRLF"
        assert_bytes "$root/old/index.md" '# Old\r\n- N and [O](old-a.md) - both\r\n' \
            "$run: the copy in a CRLF index ends in CRLF"
        assert_bytes "$root/new/index.md" '# new\n\n- [N](new-a.md) and O - both\n' \
            "$run: the copy in a new index is LF"
    done
}

test_parity_path_containing_a_tab() {
    local root tabbed py_root
    if [ "$OKF_HAVE_PY" -ne 1 ]; then
        skip_test "python3 >= 3.11 unavailable — parity needs both runtimes"
        return
    fi
    # A FILENAME CONTAINING A TAB. The edit record is tab-delimited, so an
    # unescaped path splits the record and every later field shifts. Measured:
    # python migrated `feedback/odd<TAB>name.md` and bash SILENTLY DID NOT —
    # the grep that re-selects a target's rows could never match a path whose
    # own tab had become a delimiter, so the file was listed in the plan with no
    # hunks under it and then skipped at apply. A silent skip, not an error.
    #
    # Fixing it needed TWO changes, and the second is the non-obvious one:
    # escaping the path field, AND matching encoded fields with `grep -F` —
    # plain grep reads the escaped `\t` in the PATTERN as a regex escape and
    # fails to match the literal two characters in the file.
    root="$(fresh_bundle "$WORKDIR")"
    py_root="$(fresh_bundle "$WORKDIR")"
    for tabbed in "$root" "$py_root"; do
        write_concept "$tabbed" "t.md" '---
type: reference
---

T.'
        command mkdir -p "$tabbed/feedback"
        command printf -- '---\nname: odd\n---\n\nSee [[t]].\n' \
            >"$tabbed/feedback/odd	name.md"
    done

    run_sh apply "$root" --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "a bundle with a tab-bearing filename applies in bash"
    run_py apply "$py_root" --confirm --allow-dirty
    assert_exit 0 "$OKF_RC" "and in python"

    assert_equals "$(tree_digest "$py_root")" "$(tree_digest "$root")" \
        "both runtimes migrate a tab-bearing path identically"
    assert_contains "$(command cat "$root/feedback/odd	name.md")" "type: feedback" \
        "the tab-bearing file was actually migrated, not silently skipped"
}

# folding_locale — an installed locale that sorts `a` before `B`, or empty. Chosen
# by behaviour: a missing locale silently falls back to C.
folding_locale() {
    local name
    for name in $(command locale -a 2>/dev/null); do
        if [ "$(command printf 'B\na\n' | LC_ALL="$name" command sort 2>/dev/null)" = $'a\nB' ]; then
            command printf '%s' "$name"
            return 0
        fi
    done
}

test_the_plan_does_not_depend_on_the_locale() {
    local loc dir out
    loc="$(folding_locale)"
    if [ -z "$loc" ]; then
        skip_test "no installed locale sorts differently from C"
        return
    fi
    # assert_bundle_moves compares plans, trees and the EXPECTED text, in both runtimes.
    local -x LC_ALL="$loc"
    # Two indexes name one concept: the first in byte order supplies the entry.
    assert_bundle_moves \
        $'MEMORY.md\t- [A](a.md) - from MEMORY\nindex-golem.md\t- [A](a.md) - from index-golem\na.md\ta' \
        $'golem/index.md\t# golem\\n\\n- [A](a.md) - from MEMORY' "file:a.md = golem"
    # Mixed-case arrivals into one directory.
    assert_bundle_moves \
        $'x/a.md\ta\ny/B.md\tb' \
        $'golem/index.md\t# golem\\n\\n- [B](B.md)\\n- [a](a.md)' \
        "dir:x = golem" "dir:y = golem"
    # Two new directories that differ in case, each holding edits to several files.
    assert_bundle_moves \
        $'MEMORY.md\t- [A](a.md) and [B](B.md)\na.md\t[B](B.md)\nB.md\t[A](a.md)' \
        $'low/index.md\t# low\\n\\n- [A](a.md) and B\nUp/index.md\t# Up\\n\\n- A and [B](B.md)' \
        "file:a.md = low" "file:B.md = Up"
    # The plan is sorted again when it is rendered, so ask for the directory order.
    dir="$WORKDIR/locale"
    command mkdir -p "$dir"
    : >"$dir/list"
    command printf 'a.md\tlow/a.md\nB.md\tUp/B.md\n' >"$dir/mapping"
    out="$(command bash -c '
        . "$0/transforms.sh"
        . "$0/moves.sh"
        plan_directory_indexes "$1" "$1/list" "$1/mapping" "$1/claimed"
    ' "$SKILL_DIR" "$dir" | command grep -o '# [a-zA-Z]*' | command tr '\n' ' ')"
    assert_equals "# Up # low " "$out" "new directories are planned in byte order"
}
