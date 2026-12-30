# shellcheck shell=bash
# check-code-health: `stdout_is_output` in librarian.toml (#1388)
#
# review-audit installs without the workflow plugin, so check-code-health has its own
# small reader for this one key, in each runtime. The cases below give the same files to
# both and to the real loader: a file that they read differently is a bug in one of them.
#
# Sourced, not executed. SK_HEALTH, REAL_BASH, REPO_ROOT and HAVE_PY come from the entry
# point; stdout_sandbox and STDOUT_LIST from 20-code-health.sh.

# health_toml IMPL — run the scan in $dir. Sets RC, ERR and PRINTS, the files whose print
# is reported. Callers set $dir from another name: stdout_sandbox has its own `dir`.
health_toml() {
    local force=0 out
    [ "$1" = py ] || force=1
    RC=0
    out="$(cd "$dir" && command env PATTERNS_FORCE_BASH="$force" "$REAL_BASH" "$SK_HEALTH/patterns.sh" \
        "$STDOUT_LIST" 2>"$dir/err")" || RC=$?
    ERR="$(command cat "$dir/err")"
    PRINTS="$(command printf '%s\n' "$out" | command awk -F '\t' '$4 ~ /print/ { sub(".*/", "", $1); printf "%s ", $1 }')"
}

# toml_case LABEL BODY WANT [hidden|newer] — WANT is the files still reported, or
# `refused`: librarian.toml is then named, or .librarian.toml with `hidden`. `newer` is a
# file with keys of a newer librarian, which only the loader refuses.
toml_case() {
    local label="$1" want="$3" name=librarian.toml impl loader=0 impls=sh items reported=""
    [ "$HAVE_PY" -ne 1 ] || impls="sh py"
    [ "${4:-}" != hidden ] || name=.librarian.toml
    command printf 'schema_version = 1\n%b' "$2" >"$dir/librarian.toml"
    items="$(cd "$dir" && command env CLAUDE_CONFIG_DIR="$dir/config" PATTERNS_FORCE_BASH=1 "$REAL_BASH" \
        "$REPO_ROOT/plugins/workflow/scripts/librarian-config.sh" get pre_review.stdout_is_output 2>/dev/null)" || loader=$?
    for impl in $impls; do
        health_toml "$impl"
        if [ "$want" = refused ]; then
            assert_equals "1:" "$RC:$PRINTS" "$label ($impl): exit 1 and no rows"
            assert_contains "$ERR" "$dir/$name: " "$label ($impl): names the file"
        else
            assert_equals "0:$want" "$RC:$PRINTS" "$label ($impl)"
        fi
    done
    if [ "$want" = refused ]; then
        assert_equals "4" "$loader" "$label: the loader refuses it too"
        return 0
    fi
    if [ "${4:-}" = newer ]; then
        assert_equals "4" "$loader" "$label: the loader refuses a key it does not know"
        return 0
    fi
    case "$loader" in 0 | 3) ;; *) assert_equals "0 or 3" "$loader" "$label: the loader reads it" ;; esac
    case "$items" in *cli.py*) ;; *) reported="cli.py " ;; esac
    case "$items" in *other.py*) ;; *) reported="${reported}other.py " ;; esac
    assert_equals "$want" "$reported" "$label: the loader gives the same list"
}

test_health_toml_values() {
    local dir sb RC ERR PRINTS
    stdout_sandbox sb
    dir="$sb"
    toml_case "one pattern" '[pre_review]\nstdout_is_output = ["src/cli.py"]\n' "other.py "
    assert_equals "" "$ERR" "without a notice"
    toml_case "over several lines" "[pre_review]\nstdout_is_output = [ # a ] \"\n  'src/cli.py'\n  , # b\n\n  \"src/other.py\",\n]  # c" ""
    toml_case "an empty list" '[pre_review]\nstdout_is_output = []\n' "cli.py other.py "
    toml_case "the key unset" '[pre_review]\ntest_patterns = ["src/*"]\n[golem]\nlevel = 2\n' "cli.py other.py "
    toml_case "the same name in another table" '[later]\nstdout_is_output = ["src/*"]\n' "cli.py other.py " newer
}

# A newer librarian may have keys that this version does not know.
test_health_toml_ignores_other_keys() {
    local dir sb RC ERR PRINTS
    stdout_sandbox sb
    dir="$sb"
    toml_case "unknown keys" '[later]\na = true\nb = 1.5\nc = 2027-01-01\nd = "x"\ne = ["y",\n"z"]\n[pre_review]\nnew = false\nstdout_is_output = ["src/cli.py"]\n' "other.py " newer
}

# The loader's own bash fallback refuses a CRLF file, so these do not use toml_case.
test_health_toml_line_ends_and_control_characters() {
    local dir sb RC ERR PRINTS impl body impls=sh
    [ "$HAVE_PY" -ne 1 ] || impls="sh py"
    stdout_sandbox sb
    dir="$sb"
    for impl in $impls; do
        for body in 'stdout_is_output = ["src/cli.py"]' 'stdout_is_output = [ # c\r\n  "src/cli.py", # d\r\n\r\n]'; do
            command printf 'schema_version = 1\r\n\r\n[pre_review]\r\n%b\r\n' "$body" >"$dir/librarian.toml"
            health_toml "$impl"
            assert_equals "0:other.py " "$RC:$PRINTS" "a CRLF file ($impl): $body"
        done
        for body in '# a\rb\n' '# \001\n' '# \177\n' 'a = [\n# \033\n]\n' '\r\r\n' '# no line end\r'; do
            command printf 'schema_version = 1\n%b' "$body" >"$dir/librarian.toml"
            health_toml "$impl"
            assert_equals "1:" "$RC:$PRINTS" "a control character ($impl): $body"
        done
    done
}

# The loader has no repo level outside a repo, so neither has this scanner.
test_health_toml_outside_a_checkout() {
    local dir sb RC ERR PRINTS impl name impls=sh
    [ "$HAVE_PY" -ne 1 ] || impls="sh py"
    stdout_sandbox sb "stdout_is_output:" "  - src/other.py"
    dir="$sb"
    command rm -rf "${dir:?}/.git"
    for name in librarian.toml .librarian.toml; do
        command printf 'schema_version = 1\n[pre_review]\nstdout_is_output = ["src/cli.py"]\n' >"$dir/$name"
        for impl in $impls; do
            health_toml "$impl"
            assert_equals "0:cli.py " "$RC:$PRINTS" "$name is not read, the YAML file is ($impl)"
            assert_contains "$ERR" "git finds no checkout here, so librarian.toml is not read" "and it says so ($impl)"
        done
        command rm "$dir/$name"
    done
    for impl in $impls; do
        health_toml "$impl"
        assert_not_contains "$ERR" "no checkout" "nothing to say without the file ($impl)"
    done
}

test_health_toml_refusals() {
    local dir sb RC ERR PRINTS impl impls=sh
    [ "$HAVE_PY" -ne 1 ] || impls="sh py"
    stdout_sandbox sb "stdout_is_output:" "  - src/*.py"
    dir="$sb"
    toml_case "not an array" '[pre_review]\nstdout_is_output = "src/cli.py"\n' refused
    toml_case "a number in the array" '[pre_review]\nstdout_is_output = [1]\n' refused
    toml_case "an empty item" '[pre_review]\nstdout_is_output = ["src/cli.py", ""]\n' refused
    toml_case "a tab in an item" '[pre_review]\nstdout_is_output = ["src/\tcli.py"]\n' refused
    toml_case "an array that is not closed" '[pre_review]\nstdout_is_output = ["src/cli.py",\n' refused
    toml_case "a missing comma" '[pre_review]\nstdout_is_output = ["a" "b"]\n' refused
    toml_case "the key twice" '[pre_review]\nstdout_is_output = ["a"]\nstdout_is_output = ["b"]\n' refused
    toml_case "the table twice" '[pre_review]\n[golem]\n[pre_review]\n' refused
    toml_case "not a table" 'pre_review = 3\n' refused
    toml_case "not TOML" 'garbage\n' refused
    command rm "$dir/librarian.toml"
    command mkdir "$dir/librarian.toml"
    for impl in $impls; do
        health_toml "$impl"
        assert_equals "1:" "$RC:$PRINTS" "a directory in its place ($impl)"
    done
    command rmdir "$dir/librarian.toml"
    for impl in $impls; do
        command ln -sf /dev/null "$dir/librarian.toml"
        health_toml "$impl"
        assert_equals "1:" "$RC:$PRINTS" "a device in its place ($impl)"
        command ln -sf "$dir/none" "$dir/librarian.toml"
        health_toml "$impl"
        assert_equals "1:" "$RC:$PRINTS" "a dangling link in its place ($impl)"
    done
    # The loader refuses the hidden name even beside a good librarian.toml.
    command rm "$dir/librarian.toml"
    command ln -s "$dir/none" "$dir/.librarian.toml"
    for impl in $impls; do
        health_toml "$impl"
        assert_equals "1:" "$RC:$PRINTS" "a dangling link with the hidden name ($impl)"
    done
    command rm "$dir/.librarian.toml"
    command printf 'schema_version = 1\n' >"$dir/.librarian.toml"
    toml_case "the hidden name beside it" '[pre_review]\nstdout_is_output = ["src/cli.py"]\n' refused hidden
    command rm "$dir/librarian.toml"
    for impl in $impls; do
        health_toml "$impl"
        assert_equals "1:" "$RC:$PRINTS" "the hidden name alone ($impl)"
        assert_contains "$ERR" ".librarian.toml: is not read; rename it to librarian.toml" "and it says what to do ($impl)"
    done
    : >"$STDOUT_LIST"
    for impl in $impls; do
        health_toml "$impl"
        assert_equals "0:" "$RC:$ERR" "an empty list has nothing to scan ($impl)"
    done
}

# Valid TOML that only a real parser reads: the fallback refuses it, never skips it.
test_health_toml_outside_the_subset() {
    local dir sb RC ERR PRINTS body
    stdout_sandbox sb
    dir="$sb"
    for body in 'pre_review.stdout_is_output = ["src/cli.py"]' 'pre_review = { stdout_is_output = ["src/cli.py"] }' \
        '["pre_review"]\nstdout_is_output = ["src/cli.py"]' '[pre_review]\n"stdout_is_output" = ["src/cli.py"]' \
        '[pre_review]\nstdout_is_output = ["src/c\\u006ci.py"]'; do
        command printf 'schema_version = 1\n%b\n' "$body" >"$dir/librarian.toml"
        health_toml sh
        assert_equals "1:" "$RC:$PRINTS" "bash refuses: $body"
        [ "$HAVE_PY" -eq 1 ] || continue
        health_toml py
        assert_equals "0:other.py " "$RC:$PRINTS" "python reads: $body"
    done
}

# The one way the fallback is looser: it does not check another key's value.
test_health_toml_bad_value_of_another_key() {
    local dir sb RC ERR PRINTS
    stdout_sandbox sb
    dir="$sb"
    command printf 'schema_version = 1\na = 1x\n[pre_review]\nstdout_is_output = ["src/cli.py"]\n' >"$dir/librarian.toml"
    health_toml sh
    assert_equals "0:other.py " "$RC:$PRINTS" "bash still reads the declared list"
    [ "$HAVE_PY" -eq 1 ] || return 0
    health_toml py
    assert_equals "1:" "$RC:$PRINTS" "python refuses the file"
}

test_health_toml_wins_over_yaml() {
    local dir sb RC ERR PRINTS impl impls=sh
    [ "$HAVE_PY" -ne 1 ] || impls="sh py"
    stdout_sandbox sb "stdout_is_output:" "  - src/other.py"
    dir="$sb"
    for impl in $impls; do
        command printf 'schema_version = 1\n[pre_review]\nstdout_is_output = ["src/cli.py"]\n' >"$dir/librarian.toml"
        health_toml "$impl"
        assert_equals "0:other.py " "$RC:$PRINTS" "librarian.toml replaces the YAML's list ($impl)"
        assert_contains "$ERR" ".claude/pre-review.yml is deprecated; move its settings to the [pre_review] table of librarian.toml" "with the notice ($impl)"
        command printf 'schema_version = 1\n' >"$dir/librarian.toml"
        health_toml "$impl"
        assert_equals "0:cli.py " "$RC:$PRINTS" "the YAML's counts when the key is unset ($impl)"
    done
}
