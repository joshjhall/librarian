#!/usr/bin/env bash
# Isolated python3 launches in plugins/ (#1784).
#
# The plugin tools run inside checkouts. A `python3` started without `-I` imports
# `sitecustomize.py` from the current directory when PYTHONPATH has an empty or
# relative entry, so a committed file would run code. `python3 -` searches the
# current directory even with a clean PYTHONPATH.
#
# Two checks:
#   1. A source scan: every launch passes `-I` as its first argument. It reads
#      *.sh, the shell fences in *.md, and in *.py every `sys.executable` and
#      each "python3" in an argument list or assigned to a name. Python that
#      starts it through a shell string or an aliased import is not seen.
#   2. A behavioral run: each `exec python3` shim, started with a planted
#      sitecustomize.py, does not run it. The same shim with `-I` removed must
#      run it on the way to its .py file, or the case proves nothing.
#
# Only the name `python3` is scanned: that is what every shim calls, and a bare
# `python` in a template is the target repo's own environment.
#
# The scan reads one line at a time. An interpreter held in a variable, or a
# launch continued onto the next line, hides its arguments, so both are reported.
# Shims that only call python3 deeper in (the waiters, gitlab-batch.sh) are
# covered by the scan alone.
#
# Deliberate exception: `# lint-allow-unisolated-python: <reason>` on the line.
# The reason is required.
#
# Without python3 >= 3.11 only the behavioral case skips.

set -euo pipefail

SCRIPT_DIR="$(cd "$(command dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PLUGINS_DIR="$REPO_ROOT/plugins"

GIT_SCRUB=(GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES)

# shellcheck source=tests/lib/harness.sh
source "$SCRIPT_DIR/lib/harness.sh"
# shellcheck source=bin/bounded-run.sh
source "$REPO_ROOT/bin/bounded-run.sh"

test_suite "Isolated python3 launches in plugins (#1784)"

SANDBOX="$(command mktemp -d "${TMPDIR:-/tmp}/lint-python-isolation.XXXXXX")"
trap 'command rm -rf "$SANDBOX"' EXIT

# Below the real counts (31+ files launch python3), so a broken discovery fails
# and a new or removed tool does not.
MIN_LAUNCHES=40
MIN_SHIMS=20

# scan_file FILE — print `bad<TAB>line<TAB>text` per violation and `ok<TAB>line`
# per isolated launch.
scan_file() {
    command awk -v kind="${1##*.}" '
    function report(verdict) {
        if (verdict == "bad" && $0 ~ /# lint-allow-unisolated-python: *[^ ]/) return
        if (verdict == "ok") print "ok\t" FNR
        else print "bad\t" FNR "\t" $0
    }
    # A launch is either python3 in command position, whatever follows it (a bare
    # `x | python3` runs stdin), or python3 anywhere else with something after it
    # that starts like an argument. Prose such as "python3 not found" is neither.
    function in_command_position(before) {
        sub(/[A-Za-z0-9_.\/-]*$/, "", before)
        return before ~ /(^|[|;&(`!{]|(^|[ \t;&|(])(exec|command|env|xargs|if|then|else|elif|do|while|until))[ \t]*$/ ||
            before ~ /(^|[ \t;&|(])[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+$/
    }
    function scan_shell(text,    before, rest) {
        if (text ~ /=["\047]?([$][(]command -v +)?python3([.][0-9]+)?["\047]?([ \t;)]|$)/) report("bad")
        while (match(text, /(^|[^A-Za-z0-9_.-])python3([.][0-9]+)?/)) {
            before = substr(text, 1, RSTART)
            if (before == "p") before = ""  # matched at the start of the text
            rest = substr(text, RSTART + RLENGTH)
            text = rest
            if (rest ~ /^[A-Za-z0-9_.-]/) continue
            if (rest ~ /^["\047]?[ \t]+-I/) report("ok")
            else if (in_command_position(before)) report("bad")
            else if (rest ~ /^["\047]?[ \t]+([-"\047$.\/~\\]|[<>]([^=]|$)|[0-9]>|[A-Za-z0-9_\/.-]+[.]py)/ &&
                before !~ /(command|type) +-[vVp] *$/) report("bad")
        }
    }
    kind == "md" {
        if ($0 ~ /^[ \t]*(```|~~~)/) {
            if (fence) fence = 0
            else fence = ($0 ~ /(```|~~~)[ \t]*(bash|sh|shell|zsh|console)([^A-Za-z]|$)/) ? 1 : 2
            next
        }
        if (fence != 1) next
    }
    /^[ \t]*#/ { next }
    kind == "py" {
        if (want) {
            want = 0
            report($0 ~ /^[ \t]*["\047]-I["\047]/ ? "ok" : "bad")
        }
        # Any use of sys.executable starts a launch or hides one in a name, and so
        # does a "python3" that opens a list, precedes a comma or is assigned.
        text = $0
        while (match(text, /sys[.]executable|(\[|[^=!<>]=)[ \t]*["\047]python3["\047]|["\047]python3["\047][ \t]*,/)) {
            token = substr(text, RSTART, RLENGTH)
            text = substr(text, RSTART + RLENGTH)
            if (token ~ /,$/) text = "," text
            if (text ~ /^[ \t]*,[ \t]*(#.*)?$/) want = 1
            else report(text ~ /^[ \t]*,[ \t]*["\047]-I["\047]/ ? "ok" : "bad")
        }
        next
    }
    { scan_shell($0) }
    ' "$1"
}

test_plugins_are_isolated() {
    local file row launches=0 bad=""
    while IFS= read -r file; do
        while IFS= read -r row; do
            case "$row" in
                ok*) launches=$((launches + 1)) ;;
                bad*)
                    row="${row#bad?}"
                    bad="$bad${file#"$REPO_ROOT"/}:${row%%$'\t'*}: ${row#*$'\t'}"$'\n'
                    ;;
            esac
        done < <(scan_file "$file")
    done < <(command grep -rlE 'python3|sys[.]executable' "$PLUGINS_DIR" \
        --include='*.sh' --include='*.md' --include='*.py' | command sort)
    assert_equals "" "$bad" "every python3 launch passes -I as its first argument"
    assert_true "[ $launches -ge $MIN_LAUNCHES ]" \
        "the scan found $launches isolated launches (floor $MIN_LAUNCHES)"
}

# verdict EXT TEXT — "bad", "ok" or "" for a one-snippet file.
verdict() {
    command printf '%s\n' "$2" >"$SANDBOX/snippet.$1"
    scan_file "$SANDBOX/snippet.$1" | command cut -f1 | command sort -u
}

test_scan_fires() {
    local text
    while IFS= read -r text; do
        assert_equals "bad" "$(verdict sh "$text")" "flagged: $text"
    done <<'EOF'
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
    ! python3 -c 'import sys'; then
    exec python3 "$_here/patterns.py" "$@"
    exec python3 $PY
gb_py() { python3 "$GB_PY" "$@"; }
out="$(python3 tool.py)"
LA="$(now)" command python3 - "$STATUS_FILE" <<'PY'
python3 <<'PY'
/usr/bin/python3.12 -c 'x'
"python3" "$x"
python3 \
PY=python3
PY="$(command -v python3)"
python3 -s "$x"
echo x | python3
x=$(echo y | python3)
echo x | python3; echo done
python3 < "$f"
python3 2>/dev/null
python3 >out "$x"
exec python3 tool
FOO=bar python3
find . | xargs python3
timeout 5 python3 <"$f"
timeout 5 python3 2>/dev/null
python3 -c 'x' # lint-allow-unisolated-python:
EOF
    assert_equals "bad" "$(verdict md '```bash
exec python3 "$x"
```')" "flagged in a shell fence"
    assert_equals "bad" "$(verdict py 'cmd = [sys.executable, engine]')" "flagged: sys.executable"
    assert_equals "bad" "$(verdict py 'run(["python3", engine])')" "flagged: a literal python3"
    assert_equals "bad" "$(verdict py 'cmd = [
    sys.executable,
    engine,
]')" "flagged: a list split over lines"
    while IFS= read -r text; do
        assert_contains "$(verdict py "$text")" "bad" "flagged: $text"
    done <<'EOF'
cmd = [sys.executable] + args
cmd = [sys.executable, *args]
py = sys.executable
run(sys.executable)
cmd = ["python3"] + args
py = "python3"
good = [sys.executable, "-I", a]; run([sys.executable, a])
EOF
    # One good launch must not hide a bad one on the same line.
    assert_contains "$(verdict sh 'python3 -I -c x && exec python3 "$y"')" "bad" "the second launch is read"
}

test_scan_stays_quiet() {
    local text
    while IFS= read -r text; do
        assert_not_contains "$(verdict sh "$text")" "bad" "not flagged: $text"
    done <<'EOF'
    python3 -I -c 'import sys'; then
    exec python3 -I "$_here/patterns.py" "$@"
    command -v python3 >/dev/null 2>&1 &&
    if ! command -v python3; then
    for tool in jq python3; do
    echo x | python3 -I -
# exec python3 "$_here/patterns.py"
    die_tool "python3 not found; needs Python 3.11+ (macOS: brew install python@3.11)"
    "tool: python3 is older than 3.11; refusing to run."
    "Install python3 >= 3.11 (macOS: brew install python@3.11)."
python3 -c 'x' # lint-allow-unisolated-python: a documented reason
EOF
    assert_equals "" "$(verdict md 'Prose naming `python3 -c` is not a launch.
```python
python3 "$x"
```')" "prose and other fences are not scanned"
    assert_equals "ok" "$(verdict py 'cmd = [sys.executable, "-I", engine]')" "sys.executable with -I"
    assert_equals "ok" "$(verdict py "cmd = ['python3', '-I', engine]")" "single quotes"
    assert_equals "" "$(verdict py 'if shutil.which("python3") or name == "python3":')" \
        "a lookup or a comparison"
    assert_equals "ok" "$(verdict py 'cmd = [
    sys.executable,
    "-I",
    engine,
]')" "a split list with -I on the next line"
}

# start TREE SHIM — run the shim from the planted checkout. What the planted file
# saw is left in $SEEN, one interpreter command line per start.
SEEN="$SANDBOX/seen"
start() {
    command rm -f "$SEEN"
    # An empty file list gets a scanner past its argument check, and a bad port
    # makes the event listener exit instead of serving. The status is not checked.
    (cd "$SANDBOX/checkout" && bounded_run 20 env "${GIT_SCRUB[@]/#/-u}" -uBASH_ENV \
        -uPATTERNS_FORCE_BASH PYTHONPATH=. GOLEM_EVENT_LISTEN_PORT=none \
        bash "$1/$2" list) \
        </dev/null >/dev/null 2>&1 || true
}

test_shims_do_not_run_checkout_code() {
    if ! python3 -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
        skip_test "needs python3 >= 3.11"
        return 0
    fi
    local shim open="$SANDBOX/unisolated" count=0
    env "${GIT_SCRUB[@]/#/-u}" git init -q "$SANDBOX/checkout"
    command printf 'import sys\nwith open("%s", "a") as f:\n    f.write(" ".join(sys.orig_argv) + "\\n")\n' \
        "$SEEN" >"$SANDBOX/checkout/sitecustomize.py"
    : >"$SANDBOX/checkout/list"
    command cp -R "$PLUGINS_DIR" "$open"
    while IFS= read -r shim; do
        shim="${shim#"$PLUGINS_DIR"/}"
        count=$((count + 1))
        command sed 's/python3 -I/python3/' "$PLUGINS_DIR/$shim" >"$open/$shim"

        start "$PLUGINS_DIR" "$shim"
        assert_true "[ ! -e '$SEEN' ]" "$shim: sitecustomize.py from the checkout did not run"
        start "$open" "$shim"
        assert_contains "$(command cat "$SEEN" 2>/dev/null || true)" ".py" \
            "$shim: without -I the planted file runs in the tool itself"
    done < <(command grep -rl 'exec python3' "$PLUGINS_DIR" --include='*.sh' | command sort)
    assert_true "[ $count -ge $MIN_SHIMS ]" "found $count exec shims (floor $MIN_SHIMS)"
}

run_test test_plugins_are_isolated "every python3 launch under plugins/ passes -I"
run_test test_scan_fires "the scan flags each unisolated spelling"
run_test test_scan_stays_quiet "the scan accepts isolated launches, prose and reasoned exceptions"
run_test test_shims_do_not_run_checkout_code "no exec shim runs a checkout's sitecustomize.py"

generate_report
