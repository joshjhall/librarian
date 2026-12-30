# shellcheck shell=bash
# The project's settings in librarian.toml (#1388)
#
# Area fragment of tests/validate-pre-review-gates.sh (#895). Sourced, not
# executed. Shared drivers live in tests/lib/pre-review-gates-sandbox.sh.

# toml_sandbox <varname> — a repo whose four sources each need one of the four keys:
#   gen.py    no test         -> test_skip_patterns
#   smoke.py  is a test       -> test_patterns
#   app.py    tested by checks/app-check.py -> test_discovery
#   cli.py    prints          -> stdout_is_output (and is skipped as gen.py is)
TOML_LIST=""
toml_sandbox() {
    local __out="$1" __dir="" f
    new_git_sandbox __dir || return 1
    command mkdir -p "$__dir/.claude" "$__dir/checks" "$__dir/config"
    for f in gen smoke app cli; do
        command printf 'def %s_public():\n    return 1\n' "$f" >"$__dir/$f.py"
    done
    command printf 'print("out")\n' >>"$__dir/cli.py"
    command printf 'import app\napp.app_public()\n' >"$__dir/checks/app-check.py"
    TOML_LIST="$(make_list "$__dir" gen.py smoke.py app.py cli.py)"
    printf -v "$__out" '%s' "$__dir"
}

# toml_gate <dir> — run the gate inside <dir>. Sets GATE_RC, GATE_ERR and ROWS, the
# rows that a setting can change, as `file category`.
toml_gate() {
    local force bash_out="" bash_rc="" bash_err=""
    ROWS=""
    for force in 1 0; do
        GATE_RC=0
        GATE_OUT="$(cd "$1" && command env "${GIT_SCRUB[@]/#/-u}" CLAUDE_CONFIG_DIR="$1/config" \
            PATTERNS_FORCE_BASH="$force" "$REAL_BASH" "$GATE" "$TOML_LIST" 2>"$1/err")" || GATE_RC=$?
        GATE_ERR="$(command cat "$1/err")"
        [ "$force" = 1 ] || continue
        ROWS="$(toml_rows "$1")"
        bash_rc="$GATE_RC"
        bash_out="$GATE_OUT"
        bash_err="$GATE_ERR"
    done
    assert_equals "$bash_rc" "$GATE_RC" "the same exit code with either loader runtime"
    assert_equals "$bash_out" "$GATE_OUT" "the same findings"
    assert_equals "$bash_err" "$GATE_ERR" "the same messages"
    assert_equals "$ROWS" "$(toml_rows "$1")" "the same with either loader runtime"
}
toml_rows() {
    command printf '%s\n' "$GATE_OUT" | command awk -F '\t' -v d="$1/" \
        '$3 ~ /^(missing-test-file|debug-statement)$/ { sub(d, "", $1); print $1 " " $3 }'
}

TOML_NOTHING="gen.py missing-test-file
smoke.py missing-test-file
app.py missing-test-file
cli.py debug-statement
cli.py missing-test-file"

test_toml_and_yaml_say_the_same() {
    local sb
    toml_sandbox sb || return 1
    toml_gate "$sb"
    assert_equals "$TOML_NOTHING" "$ROWS" "control: with no settings every row fires"
    assert_equals "" "$GATE_ERR" "and there is no notice"

    command printf '%s\n' 'schema_version = 1' '[pre_review]' 'test_skip_patterns = [' '  "gen.py", # generated' \
        '  "cli.py",' ']' 'test_patterns = ["smoke.py"]' 'test_discovery = ["checks/{name}-check.py"]' \
        'stdout_is_output = ["cli.py"]' >"$sb/librarian.toml"
    toml_gate "$sb"
    assert_equals "0:" "$GATE_RC:$ROWS" "librarian.toml: each key takes its rows away"
    assert_equals "" "$GATE_ERR" "without a notice"

    command rm "$sb/librarian.toml"
    command printf '%s\n' 'test_skip_patterns:' '  - gen.py' '  - cli.py' 'test_patterns:' '  - smoke.py' \
        'test_discovery:' '  - checks/{name}-check.py' 'stdout_is_output:' '  - cli.py' >"$sb/.claude/pre-review.yml"
    toml_gate "$sb"
    assert_equals "0:" "$GATE_RC:$ROWS" "the YAML file: the same"
    assert_equals "pre-review-gates.sh: .claude/pre-review.yml is deprecated; move its settings to the [pre_review] table of librarian.toml" \
        "$GATE_ERR" "with one notice"
}

test_toml_wins_per_key() {
    local sb
    toml_sandbox sb || return 1
    command printf '%s\n' 'test_skip_patterns:' '  - "*.py"' 'stdout_is_output:' '  - cli.py' >"$sb/.claude/pre-review.yml"
    command printf '%s\n' 'schema_version = 1' '[pre_review]' 'test_skip_patterns = ["gen.py"]' >"$sb/librarian.toml"
    toml_gate "$sb"
    assert_equals "smoke.py missing-test-file
app.py missing-test-file
cli.py missing-test-file" "$ROWS" "its test_skip_patterns replaces the YAML's, whose stdout_is_output still counts"
    command printf '%s\n' 'schema_version = 1' '[pre_review]' 'stdout_is_output = []' >"$sb/librarian.toml"
    toml_gate "$sb"
    assert_equals "cli.py debug-statement" "$ROWS" "an empty list is set, and turns the YAML's off"
}

test_toml_literal_test_discovery_warns() {
    local sb
    toml_sandbox sb || return 1
    command printf '%s\n' 'schema_version = 1' '[pre_review]' 'test_discovery = ["checks/app-check.py"]' >"$sb/librarian.toml"
    toml_gate "$sb"
    assert_equals "$TOML_NOTHING" "$ROWS" "an entry without {name} silences nothing"
    assert_contains "$GATE_ERR" "no {name} placeholder: checks/app-check.py" "and is reported"
}

# Unusable settings must not read as none, and must not hide the security scan.
test_unusable_toml_scans_what_it_can() {
    local sb
    toml_sandbox sb || return 1
    write_token "$sb/cli.py"
    command printf '%s\n' 'schema_version = 1' '[pre_review]' 'test_globs = ["x"]' >"$sb/librarian.toml"
    toml_gate "$sb"
    assert_exit 1 "$GATE_RC" "exit 1"
    assert_contains "$GATE_ERR" "unknown key: pre_review.test_globs" "the loader says why"
    assert_contains "$GATE_ERR" "Not scanned: ai-slop, debug-statement, missing-test-file, untested-public-api" "what did not run is named"
    assert_equals "" "$ROWS" "no row that depends on the settings"
    assert_contains "$(category_rows "$GATE_OUT" hardcoded-secret)" "cli.py" "the security scan still ran"
    command mv "$sb/librarian.toml" "$sb/.librarian.toml"
    toml_gate "$sb"
    assert_exit 1 "$GATE_RC" "the hidden name is refused too"
    assert_contains "$GATE_ERR" "rename it to librarian.toml" "and says what to do"
    : >"$TOML_LIST"
    toml_gate "$sb"
    assert_equals "0:" "$GATE_RC:$GATE_ERR" "an empty list has nothing to scan"
}

# write_token FILE — append a line that check-security reports. Split, so that this
# file does not hold one.
write_token() { command printf 'KEY = "%s%s"\n' "AKIA" "IOSFODNN7EXAMPLQ" >>"$1"; }
