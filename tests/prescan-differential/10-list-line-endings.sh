# shellcheck shell=bash
# How every scanner splits a file list into paths (#1809): the line endings, a CR
# inside a path, and a last line without an LF.
#
# Pre-scan differential suite fragment (#1824), sourced by
# tests/validate-prescan-differential.sh. Uses its WORKDIR, FIXDIR and PLUGINS_DIR.

# How a file list is split into paths (#1809): on LF only, with one CR before the
# LF dropped as part of the line ending, and a last line without an LF still read.
#
# run_list <script> <list> <sidecar> — OUT from one scanner, .sh forced to bash.
# It runs inside the list corpus, a git repo of its own, because two scanners
# resolve the repo root from the current directory.
# The git variables a hook exports would point them back at this checkout.
LISTREPO="$WORKDIR/lists"
command mkdir -p "$LISTREPO"
in_listrepo() (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY
    cd "$LISTREPO" && "$@"
)
run_list() {
    case "$1" in
        *.sh) OUT="$(PATTERNS_FORCE_BASH=1 SIZING_FORCE_BASH=1 PLAN_LENS_FORCE_BASH=1 \
            in_listrepo bash "$1" "$2" "$3" 2>&1 | command sort)" || true ;;
        *) OUT="$(in_listrepo python3 "$1" "$2" "$3" 2>&1 | command sort)" || true ;;
    esac
}

# list_sites — every script that takes a file list, bash and python, but
# drift-detect (its own case below) and agnix-normalize (needs the agnix binary).
list_sites() {
    command find "$PLUGINS_DIR" -name '*.sh' \
        -exec grep -l '^assert_file_list_shape() {' {} + |
        command grep -vE '/drift-detect/|/agnix-normalize\.sh$' | command sort
}

# make_list_corpus — LISTREPO/LEFT, small files that together make EVERY scanner
# report, and a copy of it in a directory whose name holds a CR. No path may
# contain "test" or "fixture": loop-make-it-secure skips those.
make_list_corpus() {
    local c="$LISTREPO/LEFT" cr="$1"
    command mkdir -p "$c/src" "$c/docs" "$c/agents/foo" "$c/.claude/memory"
    in_listrepo git init -q .
    command cp "$FIXDIR/src/trailing_colon.py" "$FIXDIR/src/health.py" "$FIXDIR/src/sec.py" "$c/src/"
    command printf 'proc = subprocess.Popen(["true"])\nproc.terminate()\n' >"$c/src/life.py"
    command awk 'BEGIN { print "def long_one():"; for (n = 1; n <= 900; n++) printf "    y%d = %d\n", n, n }' \
        >"$c/src/big.py"
    command cp "$FIXDIR/docs/guide.md" "$c/docs/"
    command cp "$FIXDIR/plugins/x/agents/foo/foo.md" "$c/agents/foo/"
    command printf '%s\n' '---' 'name: broken' 'description: no type key' '---' '' 'x' >"$c/.claude/memory/broken.md"
    command cp -R "$c" "$LISTREPO/LEFT${cr}RIGHT"
}

test_list_line_endings() {
    local d="$WORKDIR/listends" sh f rel want one p cr count=0
    cr="$(command printf '\r')"
    command mkdir -p "$d"
    make_list_corpus "$cr"
    command find "$LISTREPO/LEFT" -type f | command sort >"$d/lf"
    command awk '{ printf "%s\r\n", $0 }' "$d/lf" >"$d/crlf"
    command awk -v r="LEFT${cr}RIGHT" '{ sub(/LEFT/, r); print }' "$d/lf" >"$d/lone"
    # The sidecar gives sizing and plan-lens something to report.
    command awk '{ printf "5000\t0\t%s\n", $0 }' "$d/lf" "$d/lone" >"$d/side-lf"
    command awk '{ printf "5000\t0\t%s\r\n", $0 }' "$d/lf" "$d/lone" >"$d/side-crlf"
    while IFS= read -r sh; do
        [ -n "$sh" ] || continue
        count=$((count + 1))
        for f in "$sh" "${sh%.sh}.py"; do
            [ -f "$f" ] || continue # pre-review-gates.sh has no python twin
            rel="${f#"$PLUGINS_DIR"/}"
            run_list "$f" "$d/lf" "$d/side-lf"
            want="$OUT"
            # Without a row that names a listed path, every comparison below is
            # vacuous. check-repo-baseline reads the list only to see if it is empty.
            case "$f" in
                */check-repo-baseline/*) assert_not_empty "$want" "$rel: reports on the LF list" ;;
                *) assert_contains "$want" "LEFT/" "$rel: reports a path of the LF list" ;;
            esac
            run_list "$f" "$d/crlf" "$d/side-crlf"
            assert_equals "$want" "$OUT" "$rel: a CRLF list gives the findings of the LF list"
            # The same tree under a name holding a CR: same rows, that name.
            run_list "$f" "$d/lone" "$d/side-lf"
            assert_equals "${want//LEFT/LEFT${cr}RIGHT}" "$OUT" "$rel: a path holding a CR is one path"
            # A list of one path this scanner reports on, without and with its LF.
            one="$LISTREPO/LEFT/src/big.py"
            while IFS= read -r p; do
                case "$want" in *"$p"*) one="$p" && break ;; esac
            done <"$d/lf"
            command printf '%s\n' "$one" >"$d/one"
            command printf '%s' "$one" >"$d/open"
            run_list "$f" "$d/one" "$d/side-lf"
            want="$OUT"
            assert_not_empty "$want" "$rel: reports on ${one##*/} alone"
            run_list "$f" "$d/open" "$d/side-lf"
            assert_equals "$want" "$OUT" "$rel: a last line without an LF is scanned"
        done
    done < <(list_sites)
    assert_true "[ $count -ge 20 ]" "found $count scanners (floor 20)"
}

# write_ends <file> <line...> — the lines as an LF, a CRLF and an unterminated list.
write_ends() {
    local f="$1"
    shift
    command printf '%s\n' "$@" >"$f-lf"
    command printf '%s\r\n' "$@" >"$f-crlf"
    command printf '%s' "$(command cat "$f-lf")" >"$f-open"
}

# drift_rows <script> <actual> <planned> — sets ROWS to its findings, no warnings.
drift_rows() {
    run_list "$1" "$2" "$3"
    ROWS="$(command printf '%s\n' "$OUT" | command grep -vE '^  |^Warning' || true)"
}

test_drift_detect_line_endings() {
    local base="$PLUGINS_DIR/dev-core/skills/drift-detect/patterns" d="$WORKDIR/driftends" f want end order
    command mkdir -p "$d"
    # The scanner reads each list in an outer loop, where the last line must be the
    # unmatched one to matter, and in an inner loop, where it must be the match.
    write_ends "$d/planned-match-first" src/a.py src/gone.py
    write_ends "$d/actual-match-first" src/a.py extra.py
    write_ends "$d/planned-match-last" src/gone.py src/a.py
    write_ends "$d/actual-match-last" extra.py src/a.py
    # A third loop looks for the planned source of a changed test file.
    write_ends "$d/planned-source-last" src/gone.py src/b.py
    write_ends "$d/actual-source-last" src/gone.py src/b.py tests/test_b.py
    command printf 'p\rq\n' >"$d/planned-lone"
    command printf 'q\n' >"$d/actual-lone"
    # Three loops trim a planned path. "runner" has no directory or extension, so
    # the padding stays in the name the test-file loop looks for.
    command printf '\f\r %s \v\r\r\n' src/b.py runner >"$d/planned-padded"
    command printf '%s\n' src/b.py runner tests/test_runner.sh >"$d/actual-padded"
    want="$(command printf 'extra.py\t0\tunplanned-modification\tModified but not listed in plan\tMEDIUM\nsrc/gone.py\t0\tplanned-not-touched\tPlanned file not found in git diff\tHIGH')"
    for f in "$base.sh" "$base.py"; do
        for end in lf crlf open; do
            for order in match-first match-last; do
                drift_rows "$f" "$d/actual-$order-$end" "$d/planned-$order-$end"
                assert_equals "$want" "$ROWS" "${f##*/}: the $end lists give the same two findings ($order)"
            done
            drift_rows "$f" "$d/actual-source-last-$end" "$d/planned-source-last-$end"
            assert_equals "$(command printf 'tests/test_b.py\t0\tunplanned-modification\tModified but not in plan (side-effect or test)\tLOW')" \
                "$ROWS" "${f##*/}: the $end lists pair a test with its planned source"
        done
        run_list "$f" "$d/actual-lone" "$d/planned-lone"
        assert_contains "$OUT" "$(command printf 'p\rq\t0\tplanned-not-touched')" \
            "${f##*/}: a planned path holding a CR is one path"
        drift_rows "$f" "$d/actual-padded" "$d/planned-padded"
        assert_equals "$(command printf 'tests/test_runner.sh\t0\tunplanned-modification\tModified but not in plan (side-effect or test)\tLOW')" \
            "$ROWS" "${f##*/}: whitespace around a planned path is trimmed in every loop"
    done
}
