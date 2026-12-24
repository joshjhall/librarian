# shellcheck shell=bash
# Fixture sandbox for the check-repo-baseline suites. Sourced, not executed.
#
# The caller sets SCRIPT_DIR and REPO_ROOT and has sourced harness.sh. This file
# builds a clean base repo ($FX/good); `fixture NAME ROWS` copies it, the caller
# edits the copy, `scan_all` runs both runtimes over every fixture and
# `test_fixture` compares the whole row set.
#
# shellcheck disable=SC2164,SC2034 # callers run under `set -e` and read CI
:

# The ONE place the spec's location is named. #1270 will delete this copy in
# favor of joshjhall/containers-db's baseline/; that change repoints this line.
SPEC_DIR="$REPO_ROOT/plugins/dev-core/skills/repo-baseline"
SK="$REPO_ROOT/plugins/review-audit/skills/check-repo-baseline"
BATCH=6

IMPLS="sh"
if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    IMPLS="sh py"
fi

# PHYSICAL path: on macOS $TMPDIR is a symlink and git prints the resolved one.
WORKDIR="$(command mktemp -d)"
WORKDIR="$(cd "$WORKDIR" && command pwd -P)"
trap 'command rm -rf "$WORKDIR"' EXIT
FX="$WORKDIR/fx"
OUT="$WORKDIR/out"
command mkdir -p "$FX" "$OUT"
printf 'README.md\njustfile\n' >"$WORKDIR/list"
: >"$WORKDIR/empty"

render() { # dir platform
    bash "$SPEC_DIR/templates/render.sh" --slices shell,python --ci "$2" --out "$1" >/dev/null
    printf 'echo hi\n' >"$1/bin/b.sh"
    printf 'print(1)\n' >"$1/bin/a.py"
    printf '# Demo\n\nRun `just lint`, `just test` and `just install-hooks`.\n' >"$1/README.md"
}

# fixture NAME EXPECTED — start NAME from the clean base and enter it. EXPECTED is
# one `category file certainty` row per line, or empty for a clean scan.
NAMES=""
fixture() {
    NAMES="$NAMES $1"
    printf '%s\n' "$2" | command sed '/^$/d' | command sort >"$OUT/$1.want"
    [ -d "$FX/$1" ] || command cp -R "$FX/good" "$FX/$1"
    cd "$FX/$1"
}

# edit FILE SED-EXPR... — portable in-place sed. An edit that changes nothing would
# leave a silent fixture passing on the clean base, so it stops the suite.
edit() {
    local f="$1" args=() e
    shift
    for e in "$@"; do args+=(-e "$e"); done
    command sed -E "${args[@]}" "$f" >"$WORKDIR/edit.tmp"
    if command cmp -s "$WORKDIR/edit.tmp" "$f"; then
        printf 'fixture %s: no line of %s matches: %s\n' "${PWD##*/}" "$f" "$*" >&2
        exit 1
    fi
    command cat "$WORKDIR/edit.tmp" >"$f"
}

# without TOOL-ERE FILE... — drop every mention of a tool. Some of the files may not
# name it, but if none does, the suite stops, as for `edit`.
without() {
    local rx="$1" f found=0
    shift
    for f in "$@"; do
        command grep -qE "$rx" "$f" || continue
        edit "$f" "s/$rx/zzz/g"
        found=1
    done
    [ "$found" -eq 1 ] || {
        printf 'fixture %s: no file names: %s (looked in: %s)\n' "${PWD##*/}" "$rx" "$*" >&2
        exit 1
    }
}

# A whole test selector: the label, the fallback and the diff. The base repo keeps
# it in its test entry point, which both sides call.
selector() {
    command cat <<'EOF'
case "$PR_LABELS" in *ci::full-tests*) ALL=1 ;; esac
[ -f tests/map ] || { echo "full suite: no map"; ALL=1; }
[ -n "$ALL" ] || git diff --name-only "$BASE...HEAD"
EOF
}

CI=.github/workflows/ci.yml
render "$FX/good" github
(
    cd "$FX/good"
    printf '# Agents\n' >CLAUDE.md
    command ln -s CLAUDE.md AGENTS.md
    selector >"$WORKDIR/run.sh"
    command cat tests/run.sh >>"$WORKDIR/run.sh"
    command cat "$WORKDIR/run.sh" >tests/run.sh
)

scan() { # impl name
    cd "$FX/$2"
    local rc=0
    if [ "$1" = py ]; then
        python3 "$SK/patterns.py" "$WORKDIR/list" >"$OUT/$2.$1.raw" 2>"$OUT/$2.$1.err" || rc=$?
    else
        PATTERNS_FORCE_BASH=1 bash "$SK/patterns.sh" "$WORKDIR/list" >"$OUT/$2.$1.raw" 2>"$OUT/$2.$1.err" || rc=$?
    fi
    printf '%s' "$rc" >"$OUT/$2.$1.rc"
}

scan_all() { # scan every fixture with every runtime, a batch at a time
    local n=0 name impl
    for name in $NAMES; do
        (
            cd "$FX/$name"
            command git init -q .
            command git add -A
            for impl in $IMPLS; do scan "$impl" "$name"; done
        ) &
        n=$((n + 1))
        [ $((n % BATCH)) -ne 0 ] || wait
    done
    wait
    cd "$REPO_ROOT"
}

rows() { # impl name -> `category file certainty`, sorted
    command awk -F '\t' -v r="$FX/$2/" 'index($1, r) == 1 { $1 = substr($1, length(r) + 1) }
        { print $3 " " $1 " " $5 }' "$OUT/$2.$1.raw" | command sort
}

test_fixture() {
    local impl
    for impl in $IMPLS; do
        assert_equals "0" "$(command cat "$OUT/$CASE.$impl.rc")" "$CASE ($impl): exits 0"
        assert_equals "$(command cat "$OUT/$CASE.want")" "$(rows "$impl" "$CASE")" "$CASE ($impl): exact row set"
        assert_equals "" "$(command cat "$OUT/$CASE.$impl.err")" "$CASE ($impl): nothing on stderr"
    done
    [ "$IMPLS" = sh ] ||
        assert_equals "$(command cat "$OUT/$CASE.sh.raw")" "$(command cat "$OUT/$CASE.py.raw")" "$CASE: runtimes emit identical bytes"
}

# A suite that tested only the fallback must not read as a full pass.
test_python_half_ran() {
    if [ "$IMPLS" = sh ]; then
        skip_test "no python3 >= 3.11: patterns.py and runtime parity were not tested"
        return
    fi
    assert_equals "sh py" "$IMPLS" "both runtimes ran"
}
